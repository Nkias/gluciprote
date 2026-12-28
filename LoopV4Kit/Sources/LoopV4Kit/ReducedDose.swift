// « Dose à confirmer » réduite (V104, décision de conception : éviter la double dose, voir et confirmer ce qui a
// été fait dans le Dashboard). Quand une partie de la dose demandée est partie entre-temps, seul le reste est proposé et
// une carte le dit jusqu'à « J'ai vérifié ». Type enregistré, règles pures et magasin : rien n'est envoyé ici.
import Foundation

public struct ReducedDose: Codable, Equatable, Sendable, Identifiable {
    public enum Outcome: String, Sendable {
        /// Écran Bolus proposé, rien de confirmé.
        case awaiting
        /// Dose confirmée, remise à la pompe, pas encore de réponse.
        case sending
        /// Acceptée par la pompe.
        case sent
        case notSent, toVerify, duo, square, nothingLeft
    }

    /// Sans réponse enregistrée après ce délai (application relancée par exemple) : à vérifier.
    public static let answerDelay: TimeInterval = 30 * 60

    public var id: UUID
    public var requested: Double
    public var requestedAt: Date
    /// Total déduit : ce qui est parti depuis la demande.
    public var alreadySent: Double
    /// Heures des bolus partis depuis la demande, si le journal de l'insuline les connaît.
    public var sentTimes: [Date]?
    public var remaining: Double
    public var reducedAt: Date
    /// Valeur d'`Outcome`, gardée en texte : une valeur inconnue se relit « à vérifier ».
    public var state: String
    public var stateAt: Date
    /// Dose réellement confirmée dans l'écran Bolus.
    public var confirmedUnits: Double?

    public init(id: UUID = UUID(), requested: Double, requestedAt: Date, alreadySent: Double, remaining: Double,
                sentTimes: [Date]? = nil, now: Date) {
        self.id = id
        self.requested = requested
        self.requestedAt = requestedAt
        self.alreadySent = alreadySent
        self.remaining = remaining
        self.sentTimes = sentTimes
        reducedAt = now
        state = (remaining > 0 ? Outcome.awaiting : .nothingLeft).rawValue
        stateAt = now
    }

    /// Ce qu'il reste à proposer d'une dose demandée.
    public enum Reading: Equatable, Sendable {
        /// Rien n'est parti : la dose d'origine, sans carte ni texte.
        case unchanged
        /// `remaining` : 0 quand tout est déjà parti.
        case reduced(remaining: Double, alreadySent: Double)
        /// Bolus illisibles : rien n'est prérempli.
        case unreadable
    }

    /// Même calcul et mêmes arguments que `UserDoseGate.stillToConfirm` ; 0,01 U : même marge que l'écran Bolus.
    public static func reading(requested: Double, bolusSince: Double?, partsSince: Double) -> Reading {
        guard let remaining = UserDoseGate.stillToConfirm(requested: requested, bolusSince: bolusSince, partsSince: partsSince),
              let bolusSince else { return .unreadable }
        let sent = max(0, bolusSince, partsSince)
        return sent > 0.01 ? .reduced(remaining: remaining, alreadySent: sent) : .unchanged
    }

    /// Heures des bolus réellement injectés depuis la demande.
    public static func times(of entries: [InsulinLogEntry], since: Date) -> [Date]? {
        let times = entries.filter { $0.kind == .bolus && $0.injected && $0.date >= since }.map(\.date).sorted()
        return times.isEmpty ? nil : times
    }

    // MARK: Textes

    private static func units(_ value: Double) -> String { LoopActions.number(value) + " U" }

    /// Ligne en haut de l'écran Bolus : pourquoi la dose préremplie est plus petite.
    public func screenNotice(timeZone: TimeZone = .current) -> String {
        "\(Self.units(requested)) demandées à \(LoopActions.time(requestedAt, timeZone)), "
            + "\(Self.units(alreadySent)) déjà parties depuis : reste \(Self.units(remaining))"
    }

    public func requestedText(timeZone: TimeZone = .current) -> String {
        "Demandé : \(Self.units(requested)) à \(LoopActions.time(requestedAt, timeZone))"
    }

    public func alreadySentText(timeZone: TimeZone = .current) -> String {
        let times = (sentTimes ?? []).map { LoopActions.time($0, timeZone) }.joined(separator: ", ")
        return "Déjà parti entre-temps : \(Self.units(alreadySent))" + (times.isEmpty ? "" : " (à \(times))")
    }

    public var remainingText: String { "Reste proposé : \(Self.units(remaining))" }

    /// Résultat à afficher : sans réponse depuis 30 min, à vérifier.
    public func outcome(now: Date) -> Outcome {
        let stored = Outcome(rawValue: state) ?? .toVerify
        if stored == .awaiting || stored == .sending, now.timeIntervalSince(stateAt) >= Self.answerDelay { return .toVerify }
        return stored
    }

    public func outcomeText(now: Date, timeZone: TimeZone = .current) -> String {
        switch outcome(now: now) {
        case .awaiting: return "En attente de ta confirmation dans l'écran Bolus"
        case .sending: return "Confirmé, en attente de la réponse de la pompe"
        case .sent:
            return "Parti : \(Self.units(confirmedUnits ?? remaining)) à \(LoopActions.time(stateAt, timeZone)), accepté par la pompe"
        case .notSent:
            return confirmedUnits == nil ? "Non parti : écran fermé sans confirmer" : "Non parti : la pompe n'a rien reçu"
        case .toVerify:
            // Rien n'a été remis à la pompe depuis cet écran : ne pas parler d'elle.
            if state == Outcome.awaiting.rawValue { return "Jamais confirmée dans l'écran Bolus : vérifie le Log" }
            return confirmedUnits == nil ? "À vérifier dans le Log" : "À vérifier dans le Log : la pompe n'a pas confirmé"
        case .duo: return "Lancé en bolus duo"
        case .square: return "Lancé en bolus carré"
        case .nothingLeft: return "Rien de plus à envoyer"
        }
    }
}

/// Cartes « dose réduite » dans l'App Group : gardées jusqu'à « J'ai vérifié », même après relance. Relu à chaque accès.
public final class ReducedDoseLedger: @unchecked Sendable {
    public static let shared = ReducedDoseLedger(fileURL: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("reduced-dose.json"))
    public static let didChange = Notification.Name("glucoprot.reducedDose.didChange")

    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) { self.fileURL = fileURL }

    /// La plus récente d'abord.
    public var cards: [ReducedDose] {
        lock.withLock { (load() ?? []).sorted { $0.reducedAt > $1.reducedAt } }
    }

    /// Nouvelle carte ; la même demande rouverte avant toute confirmation met sa carte à jour. Rend l'identifiant.
    @discardableResult
    public func record(_ card: ReducedDose) -> UUID {
        var card = card
        mutate { list in
            let open = [ReducedDose.Outcome.awaiting.rawValue, ReducedDose.Outcome.notSent.rawValue]
            if let index = list.firstIndex(where: {
                abs($0.requestedAt.timeIntervalSince(card.requestedAt)) < 0.001 && $0.requested == card.requested
                    && open.contains($0.state)
            }) {
                card.id = list[index].id
                list[index] = card
            } else {
                list.append(card)
            }
        }
        return card.id
    }

    /// Dose confirmée dans l'écran Bolus, juste avant la pompe.
    public func sending(_ id: UUID, units: Double, now: Date) {
        change(id, to: .sending, now: now) { $0.confirmedUnits = units }
    }

    /// Réponse de la pompe. Une erreur ne prouve pas que rien n'est parti (à vérifier), sauf refus avant tout envoi
    /// (`nothingSent`, par exemple pompe jamais jointe).
    public func sendResult(_ id: UUID, accepted: Bool, nothingSent: Bool = false, now: Date) {
        change(id, to: accepted ? .sent : (nothingSent ? .notSent : .toVerify), now: now)
    }

    /// Écran Bolus fermé : « non parti » seulement si rien n'y a été confirmé.
    public func editorClosed(_ id: UUID, now: Date) {
        change(id, to: .notSent, now: now, onlyFrom: .awaiting)
    }

    public func splitStarted(_ id: UUID, square: Bool, now: Date) {
        change(id, to: square ? .square : .duo, now: now)
    }

    /// Dose déclarée faite au PDM, ou résultat impossible à connaître.
    public func toVerify(_ id: UUID, now: Date) { change(id, to: .toVerify, now: now) }

    /// « J'ai vérifié » : ferme la carte, n'envoie rien.
    public func dismiss(_ id: UUID) {
        mutate { $0.removeAll { $0.id == id } }
    }

    private func change(_ id: UUID, to outcome: ReducedDose.Outcome, now: Date, onlyFrom: ReducedDose.Outcome? = nil,
                        _ edit: (inout ReducedDose) -> Void = { _ in }) {
        mutate { list in
            guard let index = list.firstIndex(where: { $0.id == id }),
                  onlyFrom == nil || list[index].state == onlyFrom?.rawValue else { return }
            list[index].state = outcome.rawValue
            list[index].stateAt = now
            edit(&list[index])
        }
    }

    private func mutate(_ edit: (inout [ReducedDose]) -> Void) {
        let changed: Bool = lock.withLock {
            guard var list = load() else { return false }
            let before = list
            edit(&list)
            guard list != before, let data = try? JSONEncoder().encode(list) else { return false }
            return (try? data.write(to: fileURL, options: .atomic)) != nil
        }
        if changed { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    /// Sous le verrou. nil : fichier présent mais illisible pour l'instant, rien n'est écrit par-dessus. Contenu
    /// indéchiffrable : mis de côté (jamais effacé), la liste repart vide.
    private func load() -> [ReducedDose]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        if let list = try? JSONDecoder().decode([ReducedDose].self, from: data) { return list }
        let aside = fileURL.appendingPathExtension("illisible-\(Int(Date().timeIntervalSince1970))")
        return (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil ? [] : nil
    }
}
