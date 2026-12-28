import Foundation

// L12-T2, relecture ciblée B (14/12) : le reste d'un repas envoyé à la pompe compte dans l'insuline active dès sa réservation
// (demande persistée, avant l'appel pompe) et jusqu'à ce que le bolus correspondant apparaisse dans le journal de la pompe.
// Sens sûr : surestimer l'insuline active. Une erreur après le début de l'appel devient une réserve incertaine gardée 6 h.

public struct RemainderReserve: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Demande admise, résultat de la pompe inconnu.
        case inFlight
        /// Livraison confirmée, pas encore visible dans le journal des bolus.
        case delivered
        /// Réception non confirmée : peut-être injectée, gardée 6 h.
        case uncertain
    }
    public var id: UUID
    public var units: Double
    public var since: Date
    public var phase: Phase
    /// Ligne de journal « livré non vu » déjà émise (une seule fois).
    public var unseenLogged: Bool?
}

public final class RemainderReserveLedger: @unchecked Sendable {
    public static let shared = RemainderReserveLedger()
    /// Une livraison confirmée jamais vue dans le journal des bolus est signalée après ce délai, mais reste comptée jusqu'à 6 h
    /// (la pompe l'a injectée : la retirer sous-estimerait l'insuline active).
    public static let deliveredNoticeDelay: TimeInterval = 30 * 60
    /// Un envoi sans résultat ni rapprochement, comme une réserve incertaine : 6 h.
    public static let lifetime: TimeInterval = SplitBolusRunner.reserveLifetime
    /// Tolérance de rapprochement des unités (pas de la pompe 0,05 U).
    static let unitsTolerance = 0.025
    static let dateLead: TimeInterval = 60

    private let lock = NSRecursiveLock()
    private let fileURL: URL
    private var reserves: [RemainderReserve] = []
    private var faultNotes: [String] = []
    /// Fenêtre de rapprochement après la demande : borne haute de l'envoi (délai pompe de 5 min, marge comprise).
    static let dateLag: TimeInterval = 600

    public init(directory: URL = SplitBolusRunner.directory) {
        fileURL = directory.appendingPathComponent("remainder-reserves.json")
        // GLUCIPROTE: fichier présent mais illisible : aucune réserve inventée, une trace est gardée pour le journal.
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let data = try? Data(contentsOf: fileURL), let list = try? JSONDecoder().decode([RemainderReserve].self, from: data) {
                reserves = list
            } else {
                UnreadableCopy.keep(fileURL)   // (V104) preuve gardée avant toute réécriture
                faultNotes.append("registre des restes de repas illisible au chargement : aucune réserve reprise, vérifier l'insuline active")
            }
        }
    }

    /// GLUCIPROTE: lignes de journal en attente (échec d'écriture ou de lecture du registre), vidées par l'appelant.
    public func takeFaultNotes() -> [String] {
        lock.withLock { let notes = faultNotes; faultNotes = []; return notes }
    }

    public var all: [RemainderReserve] { lock.withLock { reserves } }
    /// À ajouter à l'insuline active.
    public var units: Double { lock.withLock { reserves.reduce(0) { $0 + $1.units } } }

    /// Demande de reste admise et persistée : comptée immédiatement (idempotent par identifiant). Dose inconnue ou nulle : ignorée.
    /// GLUCIPROTE: renvoie vrai seulement si la réserve est bien enregistrée sur disque (ou déjà présente) : l'appelant ne doit
    /// rien envoyer à la pompe sinon (échec fermé). Dose inconnue ou nulle : rien à réserver, vrai.
    @discardableResult
    public func observePending(id: UUID, units: Double?, since: Date) -> Bool {
        guard let units, units.isFinite, units > 0 else { return true }
        lock.lock(); defer { lock.unlock() }
        guard !reserves.contains(where: { $0.id == id }) else { return true }
        reserves.append(RemainderReserve(id: id, units: units, since: since, phase: .inFlight))
        // GLUCIPROTE: écriture ratée : la réserve n'est pas gardée en mémoire, un second appel retente l'écriture.
        guard persist() else { reserves.removeAll { $0.id == id }; return false }
        return true
    }

    /// Résultat de la pompe. Non parti : retiré. Livré : gardé jusqu'au rapprochement. Incertain : gardé 6 h.
    public func resolve(id: UUID, units: Double?, since: Date, result: SplitSendResult) {
        lock.lock(); defer { lock.unlock() }
        let index = reserves.firstIndex { $0.id == id }
        switch result {
        case .notSent:
            if let index { reserves.remove(at: index); persist() }
        case .delivered, .uncertain:
            let phase: RemainderReserve.Phase = result == .delivered ? .delivered : .uncertain
            if let index {
                reserves[index].phase = phase
                if phase == .delivered { reserves[index].since = max(reserves[index].since, since) }
            } else if let units, units.isFinite, units > 0 {
                reserves.append(RemainderReserve(id: id, units: units, since: since, phase: phase))
            } else { return }
            persist()
        }
    }

    /// Un bolus du journal retire la réserve « livrée » correspondante (une réserve par bolus, jamais de double comptage).
    /// Les réserves en vol et incertaines ne sont jamais retirées par le journal : aucune attribution fiable sans identifiant.
    /// GLUCIPROTE: le bolus du journal n'a pas d'identifiant relié à l'envoi (la pompe fixe le sien). Le rapprochement est donc
    /// restreint : fenêtre [demande moins 60 s, demande plus 10 min], et la réserve n'est retirée que si UN SEUL bolus de même
    /// dose existe dans la fenêtre (tous types confondus), qu'il est automatique (le reste part en `.automatic`) et qu'aucune
    /// autre réserve de même dose ne le revendique. Au moindre doute la réserve est gardée jusqu'à 6 h (surestimation).
    public func observeBoluses(_ boluses: [InjectedBolus]?) {
        lock.lock(); defer { lock.unlock() }
        guard let boluses, reserves.contains(where: { $0.phase == .delivered }) else { return }
        func candidates(for reserve: RemainderReserve) -> [InjectedBolus] {
            boluses.filter {
                abs($0.units - reserve.units) <= Self.unitsTolerance
                    && $0.date >= reserve.since.addingTimeInterval(-Self.dateLead)
                    && $0.date <= reserve.since.addingTimeInterval(Self.dateLag)
            }
        }
        var kept: [RemainderReserve] = []
        for reserve in reserves {
            guard reserve.phase == .delivered else { kept.append(reserve); continue }
            let found = candidates(for: reserve)
            let rivals = reserves.filter { $0.id != reserve.id && $0.phase != .inFlight && abs($0.units - reserve.units) <= Self.unitsTolerance
                && abs($0.since.timeIntervalSince(reserve.since)) <= Self.dateLag + Self.dateLead }
            if found.count == 1, found[0].automatic, rivals.isEmpty { continue }
            kept.append(reserve)
        }
        guard kept.count != reserves.count else { return }
        reserves = kept
        persist()
    }

    /// Retire ce qui a dépassé 6 h. Renvoie les lignes de journal à écrire (reste livré non vu après 30 min, une seule fois).
    @discardableResult
    public func expire(now: Date) -> [String] {
        lock.lock(); defer { lock.unlock() }
        var notes: [String] = []
        var changed = false
        for index in reserves.indices where reserves[index].phase == .delivered && reserves[index].unseenLogged != true {
            let age = now.timeIntervalSince(reserves[index].since)
            if age > Self.deliveredNoticeDelay {
                reserves[index].unseenLogged = true
                notes.append("reste livré non vu dans l'historique des bolus")
                changed = true
            }
        }
        let kept = reserves.filter { reserve in
            let age = now.timeIntervalSince(reserve.since)
            return age < 0 || age <= Self.lifetime
        }
        if kept.count != reserves.count { reserves = kept; changed = true }
        if changed { persist() }
        return notes + (lock.withLock { let n = faultNotes; faultNotes = []; return n })
    }

    @discardableResult
    private func persist() -> Bool {
        // GLUCIPROTE: un échec d'écriture ne change pas la logique, il laisse une trace pour le journal.
        do {
            let data = try JSONEncoder().encode(reserves)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            faultNotes.append("registre des restes de repas non enregistré (\(error.localizedDescription)) : la réserve ne survivra pas à un redémarrage")
            return false
        }
    }
}
