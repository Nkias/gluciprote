import Foundation

// Exécution d'un bolus duo ou carré (L12-T2, décisions de conception) : suite de bolus NORMAUX envoyés par l'app,
// jamais de trame étendue. Le plan (`SplitBolusPlan`) décide ; ce fichier le persiste, le fait avancer et ne parle à la
// pompe que par des fermetures fournies par l'appelant. Prudence : un envoi n'est réputé fait qu'à livraison confirmée ;
// un envoi non résolu (incertain, ou app relancée en plein envoi) n'est jamais renvoyé et annule le reste.
// Un envoi qui n'a pas pu partir sans que rien ne soit injecté (prévision non fraîche, pompe injoignable, retard, trop proche,
// reste de repas en attente, bolus en cours) est RATTRAPÉ : ses unités s'ajoutent à l'envoi suivant (règle 2 de l'utilisateur).
// Un autre bolus (manuel, repas, correction) ne fait PAS sauter le créneau (règle 3 de l'utilisateur).

public enum SplitSendResult: Equatable, Sendable {
    case delivered
    /// Réception non confirmée : peut-être injectée.
    case uncertain
    /// Rien n'est parti (contrôle de dernière seconde, erreur avant l'envoi).
    case notSent
}

/// Insuline d'un envoi incertain (peut-être injectée) gardée dans l'insuline prévue jusqu'à ce que le journal de la pompe la montre.
public struct UncertainReserve: Codable, Equatable, Sendable {
    public var units: Double
    public var since: Date
    public init(units: Double, since: Date) { self.units = units; self.since = since }
}

public struct SplitBolusRecord: Codable, Equatable, Sendable {
    public let id: UUID
    public var plan: SplitBolusPlan
    /// Envoi parti vers la pompe sans résultat connu (persisté : au redémarrage il est traité comme incertain).
    public var inFlightIndex: Int?
    /// Identifiant propre de l'envoi en vol : seule la réponse portant cet identifiant est prise en compte.
    public var inFlightSendID: UUID?
    /// Relance de l'application : le plan a été interrompu, à annoncer une fois (notification).
    public var unseenInterruption: Bool?
    /// Heure de réservation de l'envoi en vol (contrôle final passé sous le verrou) : dès lors une annulation ne l'arrête plus.
    public var reservedAt: Date?
    /// Heure du départ de l'envoi en vol (sert au délai de non-réponse).
    public var inFlightAt: Date?
    /// Annulation demandée APRÈS la réservation : l'envoi reste suivi en vol, sauf abandon avant l'appel pompe.
    public var cancelAfterReservation: Bool?
    /// Réserves d'envois incertains, conservées après la fin du plan (persistées, survivent à la relance).
    public var reserves: [UncertainReserve]?
    /// Phrase à montrer à l'utilisateur (annulation, envoi incertain, saut).
    public var note: String?
    /// Une alerte doit être montrée (prévision basse, incertain).
    public var needsAlert: Bool
    /// Cause du dernier report : la pompe (injoignable, bolus en cours, envoi non parti par erreur pompe). Sert à choisir l'alerte
    /// quand la borne de rattrapage de 30 min est atteinte.
    public var lastPostponeWasPump: Bool?
    /// Borne de 30 min atteinte à cause de la pompe : bandeau et notification « Annuler tous les bolus » jusqu'à décision de conception.
    public var pumpNotResponding: Bool?

    public var isActive: Bool { inFlightIndex != nil || !plan.isFinished }
    /// Insuline planifiée non envoyée ; l'envoi en vol reste « en attente » tant que son résultat est inconnu.
    public var committedUnits: Double { plan.remainingPlannedUnits }
}

public struct SplitBolusEnvironment {
    public var minForecastMgdl: () -> Double?
    public var glucoseDate: () -> Date?
    public var pumpReachable: () -> Bool
    /// Envoie un bolus normal ; `completion` est appelée une fois (sur n'importe quel fil).
    public var send: (_ units: Double, _ sendID: UUID, _ completion: @escaping (SplitSendResult) -> Void) -> Void
    public var log: (_ text: String, _ alert: Bool) -> Void
    /// Raison de reporter cet envoi (reste de repas en attente) ; nil : rien ne s'y oppose.
    public var blockedReason: () -> String?
    /// Date de calcul de la prévision (nil : prise égale à la date de la dernière glycémie).
    public var forecastDate: () -> Date? = { nil }

    public init(minForecastMgdl: @escaping () -> Double?, glucoseDate: @escaping () -> Date?,
                pumpReachable: @escaping () -> Bool,
                send: @escaping (Double, UUID, @escaping (SplitSendResult) -> Void) -> Void,
                blockedReason: @escaping () -> String? = { nil }, log: @escaping (String, Bool) -> Void) {
        self.blockedReason = blockedReason
        self.minForecastMgdl = minForecastMgdl
        self.glucoseDate = glucoseDate
        self.pumpReachable = pumpReachable
        self.send = send
        self.log = log
    }
}

public final class SplitBolusRunner: @unchecked Sendable {
    public static let shared = SplitBolusRunner()
    public static let directory = GhostJournal.journalURL.deletingLastPathComponent()

    // Récursif : l'envoi est appelé sous le verrou (annulation impossible entre la vérification et l'envoi).
    private let lock = NSRecursiveLock()
    private let fileURL: URL
    private let settingsURL: URL
    private var stored: SplitBolusRecord?
    /// Branché par Loop : lance un premier passage tout de suite après le démarrage (Face ID déjà accordé).
    public var onStart: (() -> Void)?
    /// Branché par Loop : pas de la pompe et bolus maximal (nil : inconnu).
    public var limits: (() -> (pumpStep: Double?, maxBolus: Double?))?
    /// Dernière prévision et dernière glycémie connues de Loop, mises à jour à chaque boucle.
    private var observation: (forecast: Double?, glucoseDate: Date?, forecastDate: Date?)?
    /// Délai maximal entre le calcul d'une prévision et un envoi.
    public static let forecastMaxAge: TimeInterval = 5 * 60
    /// Demande un nouveau calcul de prévision à Loop (appelé hors verrou, au mieux).
    public var requestForecast: (() -> Void)?

    /// Raison de sauter si la prévision n'est pas fraîche : calculée après la dernière glycémie reçue et datée de moins de 5 min.
    static func staleForecastReason(forecastDate: Date?, glucoseDate: Date?, now: Date) -> String? {
        guard let fd = forecastDate else { return "prévision absente" }
        if now.timeIntervalSince(fd) > forecastMaxAge { return "prévision périmée (plus de 5 min)" }
        if let gd = glucoseDate, fd < gd.addingTimeInterval(-1) { return "prévision antérieure à la dernière glycémie" }
        return nil
    }
    /// Raison du dernier refus de `start`.
    public private(set) var startRefusal: String?
    /// Branché par Loop : appelé après une annulation ou une fin de plan (arrêt immédiat de la minuterie d'envois).
    public var onChange: (() -> Void)?
    /// Branché par Loop : borne de 30 min atteinte parce que la pompe ne répond pas (notification locale, journal). Appelé hors verrou.
    public var onPumpNotResponding: (() -> Void)?
    /// Branché par Loop : annule ce que Gluciprote a encore à envoyer hors du plan (reste de repas en attente ou intention,
    /// proposition de dose en attente). Appelé hors verrou.
    public var onCancelEverythingElse: (() -> Void)?
    /// Dernier contrôle « reste de repas en attente » du tick le plus récent, rejoué sous le verrou au dernier contrôle.
    private var activeBlockedReason: (() -> String?)?
    /// Envois du plan dont l'échec « non parti » vient de la pompe (marqués par l'appelant).
    private var pumpNotSent = Set<UUID>()
    public func markPumpNotSent(sendID: UUID) { lock.lock(); pumpNotSent.insert(sendID); lock.unlock() }
    /// Phrase exacte de l'alerte (décision de conception).
    public static let pumpNotRespondingText = "Pompe ne répond pas. Passez en boucle ouverte, non pilotée. Bolus à faire manuellement pour pallier le problème de pompe."
    public static let cancelAllRequested = Notification.Name("glucoprot.splitBolus.cancelAllRequested")
    private var cancelAllWanted = false
    /// Demande d'ouverture de la confirmation « Annuler tous les bolus » (action de la notification), lue une fois par le bandeau.
    public func requestCancelAllConfirmation() {
        lock.lock(); cancelAllWanted = true; lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.cancelAllRequested, object: nil) }
    }
    public func takeCancelAllRequest() -> Bool { lock.withLock { let v = cancelAllWanted; cancelAllWanted = false; return v } }
    /// Identifiants des envois émis par ce plan depuis le lancement de l'application (marqueur structuré, sans texte) :
    /// reconnaissance des envois du plan par le dernier contrôle et pour les réponses tardives.
    private var issuedSendIDs = Set<UUID>()
    /// Envois dont l'appel pompe a réellement commencé : toute erreur renvoyée ensuite est incertaine, jamais « non parti ».
    private var callStarted = Set<UUID>()
    /// POINT DE NON-RETOUR, juste avant l'appel pompe, sous le même verrou que `cancel` : si le plan a été annulé depuis la
    /// réservation, l'envoi est abandonné (rien n'est parti) et la fonction renvoie faux ; sinon l'envoi est marqué transmis
    /// (une annulation prise après sait qu'il est parti) et la fonction renvoie vrai.
    @discardableResult
    public func markCallStarted(sendID: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if abandonLocked(sendID: sendID) != nil { return false }
        callStarted.insert(sendID)
        return true
    }
    /// Délai sans réponse après lequel un envoi réservé devient incertain (même délai que les restes de repas).
    public static let noReplyDelay: TimeInterval = 5 * 60

    /// Reste-t-il des envois à faire (hors envoi en vol, suivi seulement pour sa réponse) ?
    public var hasPendingSends: Bool { record.map { !$0.plan.isFinished || $0.reservedAt != nil } ?? false }

    public init(directory: URL = SplitBolusRunner.directory) {
        fileURL = directory.appendingPathComponent("split-bolus.json")
        settingsURL = directory.appendingPathComponent("split-bolus-settings.json")
        if let data = try? Data(contentsOf: fileURL), let record = try? JSONDecoder().decode(SplitBolusRecord.self, from: data) {
            stored = record
        }
        recoverAfterRelaunch()
    }

    // MARK: Lecture

    public var record: SplitBolusRecord? { lock.withLock { stored } }
    public var isActive: Bool { record?.isActive == true }
    /// À ajouter à l'insuline active pour les garde-fous.
    public var committedUnits: Double {
        record.map { ($0.isActive ? $0.committedUnits : 0) + ($0.reserves ?? []).reduce(0) { $0 + $1.units } } ?? 0
    }
    /// Durée d'action de l'insuline : une réserve incertaine n'est jamais gardée au-delà.
    public static let reserveLifetime: TimeInterval = 6 * 3600

    /// Une réserve incertaine n'est retirée QUE par expiration (6 h), jamais par un bolus du journal : le journal ne porte pas
    /// d'identifiant d'envoi, donc aucune attribution fiable n'est possible. Surestimer l'insuline active est le sens sûr.
    public func expireReserves(now: Date) {
        lock.lock(); defer { lock.unlock() }
        guard var record = stored, let list = record.reserves, !list.isEmpty else { return }
        let kept = list.filter { now.timeIntervalSince($0.since) <= Self.reserveLifetime }
        guard kept.count != list.count else { return }
        record.reserves = kept.isEmpty ? nil : kept
        stored = record
        persist()
    }

    private static func addReserve(_ record: inout SplitBolusRecord, units: Double, since: Date) {
        record.reserves = (record.reserves ?? []) + [UncertainReserve(units: units, since: since)]
    }

    public var settings: SplitBolusSettings {
        get { (try? Data(contentsOf: settingsURL)).flatMap { try? JSONDecoder().decode(SplitBolusSettings.self, from: $0) } ?? SplitBolusSettings() }
        set { if let data = try? JSONEncoder().encode(newValue) { try? data.write(to: settingsURL, options: .atomic) } }
    }

    // MARK: Démarrage, annulation, contrôles

    /// Démarre un plan. nil : un plan est déjà actif, la dose est trop petite ou les limites de la pompe l'interdisent
    /// (`startRefusal` donne la raison). Le total du plan ne dépasse jamais le bolus maximal.
    @discardableResult
    public func start(kind: SplitBolusKind, totalUnits: Double, durationMinutes: Int?, now: Date) -> SplitBolusRecord? {
        lock.lock(); defer { lock.unlock() }
        startRefusal = nil
        if stored?.isActive == true { startRefusal = "Un bolus duo ou carré est déjà en cours."; return nil }
        let limit = limits?()
        let step = limit?.pumpStep ?? SplitBolusPlan.pumpStepUnits
        if step > SplitBolusPlan.pumpStepUnits + 1e-9 {
            startRefusal = "Le pas de la pompe (\(step) U) n'est pas géré : rien n'est lancé."; return nil
        }
        guard let maxBolus = limit?.maxBolus, maxBolus.isFinite, maxBolus > 0 else {
            startRefusal = "Bolus maximal inconnu : rien n'est lancé."; return nil
        }
        if totalUnits > maxBolus + 1e-9 {
            startRefusal = "Le total dépasse le bolus maximal (\(maxBolus) U) : rien n'est lancé."; return nil
        }
        let plan = SplitBolusPlan(kind: kind, totalUnits: totalUnits, durationMinutes: durationMinutes, start: now, settings: settings)
        guard !plan.sends.isEmpty else { startRefusal = "Dose trop petite pour la pompe."; return nil }
        var record = SplitBolusRecord(id: UUID(), plan: plan, inFlightIndex: nil, inFlightSendID: nil, note: nil, needsAlert: false)
        record.reserves = stored?.reserves
        stored = record
        persist()
        return record
    }

    /// Renvoie vrai si un envoi déjà réservé ou transmis à la pompe peut encore se terminer (il reste suivi en vol).
    @discardableResult
    public func cancel(now: Date, reason: String = "Annulé par l'utilisateur : le reste n'est pas envoyé.") -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var record = stored, record.isActive else { return false }
        var inFlight = false
        record.plan.cancelManually()
        // Envoi déjà réservé (contrôle final passé) : il part peut-être, il reste suivi comme envoi en vol.
        if record.reservedAt != nil, let i = record.inFlightIndex, record.plan.sends.indices.contains(i) {
            record.plan.sends[i].status = .pending
            record.cancelAfterReservation = true
            inFlight = true
        } else if record.inFlightIndex != nil {
            // Annulation avant réservation : rien n'est parti, l'envoi en attente est effacé et le plan se termine.
            record.inFlightIndex = nil; record.inFlightSendID = nil; record.inFlightAt = nil
        }
        record.note = inFlight ? reason + " Un envoi déjà transmis à la pompe peut encore se terminer." : reason
        record.pumpNotResponding = nil
        stored = record
        persist()
        DispatchQueue.global().async { [onChange] in onChange?() }
        return inFlight
    }

    /// « Annuler tous les bolus » : le plan, puis tout ce que Gluciprote a encore à envoyer hors du plan (reste de repas,
    /// proposition en attente). Ne touche pas à la boucle. Renvoie vrai si un envoi déjà transmis peut encore se terminer.
    @discardableResult
    public func cancelEverything(now: Date) -> Bool {
        let inFlight = cancel(now: now, reason: "Tous les bolus annulés par l'utilisateur.")
        lock.withLock {
            if stored?.pumpNotResponding == true { stored?.pumpNotResponding = nil; persist() }
        }
        DispatchQueue.global().async { [onCancelEverythingElse] in onCancelEverythingElse?() }
        return inFlight
    }

    /// Alerte « pompe ne répond pas » à montrer (bandeau) : persistante jusqu'à décision.
    public var pumpAlertShown: Bool { record?.pumpNotResponding == true }

    public func dismissPumpAlert() {
        lock.lock(); defer { lock.unlock() }
        guard stored?.pumpNotResponding == true else { return }
        stored?.pumpNotResponding = nil
        persist()
    }

    public func acknowledgeAlert() {
        lock.lock(); defer { lock.unlock() }
        stored?.needsAlert = false
        persist()
    }

    /// Boucle de Loop : dernière prévision minimale et date de la dernière glycémie.
    public func observe(forecastMinMgdl: Double?, glucoseDate: Date?, forecastDate: Date? = nil) {
        lock.withLock { observation = (forecastMinMgdl, glucoseDate, forecastDate ?? glucoseDate) }
    }

    /// Pour l'appelant qui ne sait pas si l'envoi vient du plan : nil si l'identifiant n'est pas un envoi du plan.
    public func lastMomentRefusalIfPlanSend(sendID: UUID, now: Date) -> String? {
        guard lock.withLock({ issuedSendIDs.contains(sendID) }) else { return nil }
        return lastMomentRefusal(sendID: sendID, now: now)
    }

    /// Dernier contrôle, juste avant l'envoi à la pompe : l'envoi est toujours celui du plan en cours (non annulé, non remplacé)
    /// et la prévision la plus récente reste au-dessus de 70 (inconnue : le reste est annulé). nil : l'envoi peut partir.
    public func lastMomentRefusal(sendID: UUID, now: Date) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard var record = stored, record.inFlightSendID == sendID, let i = record.inFlightIndex,
              record.plan.sends.indices.contains(i), record.plan.sends[i].status == .pending else {
            return "bolus annulé ou remplacé."
        }
        if record.reservedAt != nil { return "envoi déjà réservé : jamais de second envoi." }
        // Aucun contrôle de « bolus étranger » : un autre bolus pendant le plan ne fait plus sauter le créneau (règle 3 de l'utilisateur).
        if let why = Self.staleForecastReason(forecastDate: observation?.forecastDate, glucoseDate: observation?.glucoseDate, now: now) {
            // Prévision non fraîche : rien n'est parti, l'envoi est rattrapé (unités reportées sur le suivant ou renvoi au prochain passage).
            record.inFlightIndex = nil; record.inFlightSendID = nil; record.inFlightAt = nil
            record.note = Self.postponeText(&record, index: i, why: why, pump: false)
            stored = record
            persist()
            DispatchQueue.global().async { [requestForecast] in requestForecast?() }
            return why
        }
        // Reste de repas en attente ou admis : même section protégée que la réservation. Refus = rattrapage (.deferred).
        if let why = activeBlockedReason?() {
            record.inFlightIndex = nil; record.inFlightSendID = nil; record.inFlightAt = nil
            record.note = Self.postponeText(&record, index: i, why: why, pump: false)
            stored = record
            persist()
            return why
        }
        let d = record.plan.decision(index: i, now: now, pumpReachable: true, minForecastMgdl: observation?.forecast,
                                     glucoseDate: observation?.glucoseDate)
        switch d {
        case .send, .skip(.notDue):
            record.reservedAt = now   // réservation atomique : une annulation ultérieure ne peut plus l'arrêter
            stored = record
            persist()
            return nil
        case .skip(let why):
            // Rien n'est parti : l'appelant répond « non parti » et l'envoi est rattrapé (resolve).
            return Self.skipText(why)
        case .cancelRest(let why):
            record.plan.cancelRest()
            record.note = Self.cancelText(why)
            record.needsAlert = true
            let pumpAlert = why == .catchUpExpired && record.lastPostponeWasPump == true
            if pumpAlert { record.pumpNotResponding = true; record.note = Self.pumpNotRespondingText }
            stored = record
            persist()
            if pumpAlert { DispatchQueue.global().async { [onPumpNotResponding] in onPumpNotResponding?() } }
            return record.note
        }
    }

    /// La réservation est un POINT DE NON-RETOUR : le verrou n'est pas tenu pendant l'appel asynchrone à la pompe. Une
    /// annulation avant la réservation empêche l'envoi ; après, l'envoi reste compté en vol jusqu'à sa réponse ou son
    /// incertitude. Dernière vérification, hors de tout effet de bord sur la pompe, juste avant l'appel : si le plan a été
    /// annulé depuis la réservation, l'envoi est abandonné et la réservation libérée sous verrou, sans réserve (rien n'est parti).
    /// Renvoie la raison d'abandon, nil : l'appel peut partir (il reste alors suivi en vol).
    public func abandonIfCancelledBeforeCall(sendID: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return abandonLocked(sendID: sendID)
    }

    private func abandonLocked(sendID: UUID) -> String? {
        guard var record = stored, record.inFlightSendID == sendID, record.reservedAt != nil,
              record.cancelAfterReservation == true, let i = record.inFlightIndex,
              record.plan.sends.indices.contains(i) else { return nil }
        record.plan.sends[i].status = .cancelled
        record.inFlightIndex = nil; record.inFlightSendID = nil; record.inFlightAt = nil
        record.reservedAt = nil; record.cancelAfterReservation = nil
        record.note = "Annulé avant l'envoi : rien n'est parti."
        stored = record
        persist()
        return record.note
    }

    /// Relance de l'application : jamais de reprise automatique. Un envoi en vol est traité comme incertain (compté parti),
    /// le reste est annulé et l'interruption est annoncée une fois.
    func recoverAfterRelaunch(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard var record = stored, record.isActive else { return }
        var left = record.plan.remainingPlannedUnits
        if let i = record.inFlightIndex {
            left -= record.plan.sends[i].units
            if let r = record.reservedAt {
                record.plan.sends[i].status = .sent
                record.plan.sends[i].sentAt = now
                Self.addReserve(&record, units: record.plan.sends[i].units, since: r)
            } else {
                left += record.plan.sends[i].units   // jamais réservé : rien n'est parti, pas de réserve
            }
        }
        let uncertain = record.reservedAt != nil && record.inFlightIndex != nil
        record.inFlightIndex = nil
        record.reservedAt = nil
        record.inFlightAt = nil
        record.inFlightSendID = nil
        record.plan.cancelRest()
        let text = String(format: "%.2f", max(left, 0)).replacingOccurrences(of: ".", with: ",")
        record.note = "\(record.plan.kind.titleLabel) interrompu : \(text) U non envoyés (l'application a été relancée)."
            + (uncertain ? " Un envoi n'est pas confirmé : vérifie la pompe avant tout nouvel envoi." : "")
        record.unseenInterruption = true
        stored = record
        persist()
    }

    /// Texte de l'interruption à annoncer (une seule fois), nil sinon.
    public func takeInterruptionNotice() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard stored?.unseenInterruption == true else { return nil }
        stored?.unseenInterruption = false
        persist()
        return stored?.note
    }

    // MARK: Avancement

    /// À appeler régulièrement (chaque boucle et une minuterie d'une minute). Au plus un envoi par appel.
    /// L'envoi est appelé sous le verrou : `cancel` ne peut pas s'intercaler entre la décision et l'envoi.
    public func tick(now: Date, environment env: SplitBolusEnvironment) {
        lock.lock(); defer { lock.unlock() }
        activeBlockedReason = env.blockedReason
        guard var record = stored, record.isActive else { return }
        if let i = record.inFlightIndex {
            // Sans réponse après 5 minutes : incertain, compté parti, reste annulé, jamais de rattrapage.
            if let at = record.inFlightAt ?? record.reservedAt, now.timeIntervalSince(at) > Self.noReplyDelay {
                if let r = record.reservedAt {
                    record.plan.sends[i].status = .sent
                    record.plan.sends[i].sentAt = now
                    Self.addReserve(&record, units: record.plan.sends[i].units, since: r)
                } else {
                    record.plan.markSkipped(index: i)   // jamais réservé : rien n'est parti
                }
                record.inFlightIndex = nil
                record.inFlightSendID = nil
                record.reservedAt = nil
                record.inFlightAt = nil
                record.plan.cancelRest()
                record.note = "\(record.plan.kind.titleLabel) : envoi non confirmé, vérifier la pompe."
                record.needsAlert = true
                stored = record
                persist()
                env.log(record.note ?? "", true)
            }
            return
        }
        var toSend: (index: Int, units: Double, sendID: UUID)?
        var pumpAlert = false
        // Rattrapage : l'envoi qui ne peut pas partir est reporté (unités sur le suivant) ; vrai si le balayage peut continuer.
        func postpone(_ i: Int, _ why: String, pump: Bool = false) -> Bool {
            let before = record.note
            let text = Self.postponeText(&record, index: i, why: why, pump: pump)
            if text != before { env.log(text, false) }
            return record.plan.sends[i].status != .pending
        }
        scan: for _ in 0..<(record.plan.sends.count + 1) {
            guard let i = record.plan.nextDueIndex(now: now) else { break }
            let decision = record.plan.decision(index: i, now: now, pumpReachable: env.pumpReachable(),
                                                minForecastMgdl: env.minForecastMgdl(), glucoseDate: env.glucoseDate())
            switch decision {
            case .send:
                if let why = Self.staleForecastReason(forecastDate: env.forecastDate() ?? env.glucoseDate(), glucoseDate: env.glucoseDate(), now: now) {
                    DispatchQueue.global().async { [requestForecast] in requestForecast?() }
                    if postpone(i, why) { continue scan } else { break scan }
                }
                if let why = env.blockedReason() {
                    if postpone(i, why) { continue scan } else { break scan }
                }
                // Plafond par envoi : le bolus maximal de la pompe n'est jamais dépassé, le surplus reste reporté.
                guard let maxBolus = limits?().maxBolus, maxBolus.isFinite, maxBolus > 0 else {
                    if postpone(i, "bolus maximal de la pompe inconnu") { continue scan } else { break scan }
                }
                let stepsBefore = record.plan.sends.filter { $0.status == .pending }.reduce(0) { $0 + SplitBolusPlan.steps($1.units) }
                let units = record.plan.capSend(index: i, maxUnits: maxBolus, now: now)
                let stepsAfter = record.plan.sends.filter { $0.status == .pending }.reduce(0) { $0 + SplitBolusPlan.steps($1.units) }
                if stepsAfter < stepsBefore {
                    let text = "Plafond de la pompe : \(stepsBefore - stepsAfter) pas de 0,05 U non envoyés, aucun créneau au-delà de 30 min après le dernier envoi prévu."
                    record.note = text
                    env.log(text, false)
                }
                guard units >= SplitBolusPlan.minimumSendUnits - 1e-9 else {
                    if postpone(i, "bolus maximal de la pompe trop bas") { continue scan } else { break scan }
                }
                let sendID = UUID()
                record.inFlightIndex = i
                record.inFlightSendID = sendID
                record.inFlightAt = now
                toSend = (i, units, sendID)
            case .skip(let why):
                if postpone(i, Self.skipText(why), pump: why == .pumpUnreachable) { continue scan } else { break scan }
            case .cancelRest(let why):
                record.plan.cancelRest()
                record.note = Self.cancelText(why)
                record.needsAlert = true
                // Borne de 30 min atteinte parce que la pompe ne répond pas : alerte dédiée avec « Annuler tous les bolus ».
                if why == .catchUpExpired, record.lastPostponeWasPump == true || !env.pumpReachable() {
                    record.pumpNotResponding = true
                    record.note = Self.pumpNotRespondingText
                    pumpAlert = true
                }
                env.log(record.note ?? Self.cancelText(why), true)
            }
            break
        }
        stored = record
        persist()
        if pumpAlert { DispatchQueue.global().async { [onPumpNotResponding] in onPumpNotResponding?() } }
        guard let toSend else { return }
        issuedSendIDs.insert(toSend.sendID)
        env.send(toSend.units, toSend.sendID) { [weak self] result in
            self?.resolve(sendID: toSend.sendID, result: result, now: Date(), environment: env)
        }
    }

    /// Résultat d'un envoi, reconnu par son identifiant propre (jamais par son rang) : une réponse d'un ancien plan
    /// ou d'un envoi déjà résolu est ignorée. Livré ou incertain compte comme parti même si le plan a été annulé entre-temps.
    func resolve(sendID: UUID, result: SplitSendResult, now: Date, environment env: SplitBolusEnvironment) {
        lock.lock(); defer { lock.unlock() }
        var result = result
        if callStarted.remove(sendID) != nil, result == .notSent { result = .uncertain }
        defer { pumpNotSent.remove(sendID) }
        guard var record = stored, record.inFlightSendID == sendID, let index = record.inFlightIndex else {
            if issuedSendIDs.contains(sendID) { env.log("Réponse tardive d'un envoi déjà résolu ou expiré, ignorée.", false) }
            return
        }
        let reserveSince = record.reservedAt ?? record.inFlightAt ?? now
        record.inFlightAt = nil
        record.cancelAfterReservation = nil
        record.inFlightIndex = nil
        record.inFlightSendID = nil
        record.reservedAt = nil
        let units = record.plan.sends[index].units
        func markGone() {
            record.plan.sends[index].status = .sent
            record.plan.sends[index].sentAt = now
        }
        switch result {
        case .delivered:
            markGone()
            env.log("Envoi \(index + 1) livré : \(units) U.", false)
        case .notSent:
            // Rien n'est parti : rattrapé sur l'envoi suivant (ou renvoyé au prochain passage s'il était le dernier).
            let text = Self.postponeText(&record, index: index, why: "non parti", pump: pumpNotSent.contains(sendID))
            record.note = text
            env.log(text, false)
        case .uncertain:
            markGone()
            Self.addReserve(&record, units: units, since: reserveSince)
            record.plan.cancelRest()
            record.note = "Envoi \(index + 1) non confirmé par la pompe (peut-être injecté) : le reste est annulé. Vérifie la pompe."
            record.needsAlert = true
            env.log(record.note ?? "", true)
        }
        stored = record
        persist()
    }

    private func persist() {
        guard let stored else { return }
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: fileURL, options: .atomic) }
    }

    /// Reporte l'envoi `index` (rattrapage) et renvoie la phrase à noter et à journaliser.
    static func postponeText(_ record: inout SplitBolusRecord, index i: Int, why: String, pump: Bool) -> String {
        record.lastPostponeWasPump = pump
        let moved = record.plan.postpone(index: i)
        let text = moved ? "Envoi \(i + 1) reporté sur le suivant : \(why)."
                         : "Envoi \(i + 1) en attente de rattrapage : \(why). Il repart au prochain passage valide."
        record.note = text
        return text
    }

    static func skipText(_ why: SplitSendDecision.SkipReason) -> String {
        switch why {
        case .pumpUnreachable: return "pompe injoignable ou bolus en cours"
        case .late: return "envoi en retard"
        case .tooCloseToLastSend: return "trop proche de l'envoi précédent"
        case .notDue: return "pas encore l'heure"
        }
    }

    static func cancelText(_ why: SplitSendDecision.CancelReason) -> String {
        switch why {
        case .forecastBelowFloor: return "Prévision sous 70 mg/dL : le reste du bolus est annulé."
        case .glucoseUnknown: return "Prévision ou glycémie inconnue : le reste du bolus est annulé."
        case .glucoseStale: return "Glycémie trop ancienne : le reste du bolus est annulé."
        case .manual: return "Annulé : le reste du bolus n'est pas envoyé."
        case .catchUpExpired: return "Dernier envoi impossible à rattraper depuis plus de 30 min : le reste du bolus n'est pas envoyé."
        }
    }
}
