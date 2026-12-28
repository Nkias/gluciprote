import Foundation

// Règles de la vérification de la pompe (spec v98 1.7) : phases, décision, nuit, textes.
// Pur : rien n'est envoyé à la pompe, la décision ne concerne que le journal de Loop.

public enum PumpCheckPhase: Equatable, Sendable {
    case observation(until: Date)
    case waitingForMatch
    case active

    public static let observationDays = 7

    public var label: String {
        switch self {
        case .observation(let until):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "fr_FR")
            formatter.dateFormat = "d MMMM"
            return "Observation jusqu'au \(formatter.string(from: until))"
        case .waitingForMatch:
            return "Correction en attente : aucune concordance encore sur ce patch"
        case .active:
            return "Correction active"
        }
    }
}

public enum PumpCheckAction: String, Codable, Sendable {
    case correctNow, askConfirmation, observeOnly
}

public struct PumpCheckNotice: Equatable, Sendable {
    public var text: String
    public var deliverAt: Date
    public var asksConfirmation: Bool

    public init(text: String, deliverAt: Date, asksConfirmation: Bool) {
        self.text = text
        self.deliverAt = deliverAt
        self.asksConfirmation = asksConfirmation
    }
}

public enum PumpCheckPolicy {
    /// Une notification de nuit seulement pour un « plus » d'au moins 0,5 U.
    public static let nightAlertUnits = 0.5
    /// ... ou une basale arrêtée plus de 30 min sans que Loop le sache.
    public static let nightStopMinutes = 30.0

    private static let observationSuffix = "(observation, rien n'est corrigé)"
    private static let epsilon = 1e-9

    /// Phase d'après le début de l'observation (première lecture réussie) et les patchs déjà concordés.
    public static func phase(startedAt: Date?, now: Date, currentPatch: Int?, matchedPatches: Set<Int>) -> PumpCheckPhase {
        let start = startedAt ?? now
        let until = Calendar.current.date(byAdding: .day, value: PumpCheckPhase.observationDays, to: start)
            ?? start.addingTimeInterval(Double(PumpCheckPhase.observationDays) * 86_400)
        if now < until { return .observation(until: until) }
        if let currentPatch, matchedPatches.contains(currentPatch) { return .active }
        return .waitingForMatch
    }

    public static func decide(_ d: PumpCheckDiscrepancy, phase: PumpCheckPhase, clockSkewed: Bool, now: Date,
                              timeZone: TimeZone) -> (PumpCheckAction, PumpCheckNotice) {
        let action: PumpCheckAction
        if d.blocksCorrection || d.pausedByBolus == true || clockSkewed || phase != .active {
            action = .observeOnly
        } else if d.direction == .more && d.kind != .basalStopped {
            action = .correctNow
        } else {
            action = .askConfirmation
        }
        let notice = PumpCheckNotice(text: text(d, observation: action == .observeOnly, timeZone: timeZone),
                                     deliverAt: deliverAt(d, now: now, timeZone: timeZone),
                                     asksConfirmation: action == .askConfirmation)
        return (action, notice)
    }

    /// Nuit (0 h à 6 h) : seules les alertes importantes partent tout de suite, le reste à 6 h.
    private static func deliverAt(_ d: PumpCheckDiscrepancy, now: Date, timeZone: TimeZone) -> Date {
        guard NightWindow.contains(now, timeZone: timeZone) else { return now }
        let urgent: Bool
        switch d.kind {
        case .basalStopped:
            let minutes = (d.end ?? d.start).timeIntervalSince(d.start) / 60
            urgent = minutes > nightStopMinutes + epsilon
        case .bolus, .basal:
            urgent = d.direction == .more && d.delta >= nightAlertUnits - epsilon
        }
        return urgent ? now : sixOClock(of: now, timeZone: timeZone)
    }

    /// 6 h du jour local de la date donnée.
    private static func sixOClock(of date: Date, timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(bySettingHour: 6, minute: 0, second: 0, of: date) ?? date
    }

    /// Une confirmation donnée la nuit n'est appliquée qu'à 6 h.
    public static func applyAt(confirmedAt: Date, timeZone: TimeZone) -> Date {
        NightWindow.contains(confirmedAt, timeZone: timeZone) ? sixOClock(of: confirmedAt, timeZone: timeZone) : confirmedAt
    }

    public static func text(_ d: PumpCheckDiscrepancy, observation: Bool, timeZone: TimeZone) -> String {
        if d.ambiguousMatch == true {
            return "Rapprochement de bolus incertain. Aucune correction du journal sur cette lecture."
        }
        let pump = units(d.pumpUnits), loop = units(d.loopUnits)
        if d.pausedByBolus == true {
            return "Basale de \(hour(d.start, timeZone)) à \(hour(d.end ?? d.start, timeZone)) : la pompe indique \(pump) au lieu de \(loop). Elle suspend la basale pendant un bolus, c'est son fonctionnement normal. \(observationSuffix)"
        }
        let from = hour(d.start, timeZone), to = hour(d.end ?? d.start, timeZone)
        let body: String
        let closing: String
        switch (d.kind, d.direction) {
        case (.bolus, .more):
            body = "La pompe a délivré \(pump) à \(from), Loop comptait \(loop)."
            closing = "Insuline active corrigée."
        case (.bolus, .less):
            body = d.hasNoBolusRecord
                ? "Bolus de \(from). Loop indique \(loop). Aucune ligne correspondante dans la lecture de la pompe. Quantité délivrée inconnue."
                : "Bolus de \(from) : la pompe indique \(pump) au lieu de \(loop)."
            closing = "Corriger l'insuline active ?"
        case (.basal, .more):
            body = "La pompe a délivré \(pump) de basale de \(from) à \(to), Loop comptait \(loop)."
            closing = "Insuline active corrigée."
        case (.basal, .less):
            body = "Basale de \(from) à \(to) : la pompe indique \(pump) au lieu de \(loop)."
            closing = "Corriger l'insuline active ?"
        case (.basalStopped, _):
            body = "La pompe a arrêté la basale de \(from) à \(to) sans que Loop le sache."
            closing = "Corriger l'insuline active ?"
        }
        // Pendant l'observation, la phrase finale contredirait la mention : elle est retirée.
        return (observation || d.hasNoBolusRecord) ? "\(body) \(observationSuffix)" : "\(body) \(closing)"
    }

    public static func clockText(offset: Double) -> String {
        let minutes = Int((abs(offset) / 60).rounded())
        return "Horloge de la pompe décalée de \(minutes) min par rapport à l'iPhone. "
            + "Rien n'est corrigé tant que l'écart dépasse 2 min."
    }

    /// Alerte d'échec de lecture : 3 échecs de suite, ou plus de 2 h sans lecture réussie (à défaut, depuis le
    /// début du pilotage par Loop). Une seule alerte par épisode : l'appelant s'en charge.
    public static func failureText(consecutiveFailures: Int, lastSuccess: Date?, pilotingSince: Date?, now: Date) -> String? {
        if consecutiveFailures >= 3 {
            return "Historique de la pompe illisible (\(consecutiveFailures) échecs de suite). "
                + "La vérification ne se fait plus."
        }
        guard let reference = lastSuccess ?? pilotingSince else { return nil }
        let silence = now.timeIntervalSince(reference)
        guard silence > 2 * 3_600 + epsilon else { return nil }
        let hours = Int(silence / 3_600)
        return "Historique de la pompe non lu depuis \(hours) h. La vérification ne se fait plus."
    }

    // MARK: - Formats

    private static func units(_ value: Double) -> String { "\(LoopActions.number(value)) U" }

    /// « 12 h 30 », « 14 h ».
    static func hour(_ date: Date, _ timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let h = parts.hour ?? 0, m = parts.minute ?? 0
        return m == 0 ? "\(h) h" : "\(h) h \(m < 10 ? "0" : "")\(m)"
    }
}
