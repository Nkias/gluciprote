import Foundation

/// Provenance d'une valeur affichée (V106, lot HI). Une valeur absente reste absente : rien ne la remplace.
enum DataStatus: String, Equatable, CaseIterable {
    case observed, manual, declared, computedByLoop, loopForecast, predicted, simulated, reconstructed, unavailable

    var label: String {
        switch self {
        case .observed: "Observé"
        case .manual: "Saisie manuelle"
        case .declared: "Déclaré"
        case .computedByLoop: "Calcul de Loop"
        case .loopForecast: "Prévision de Loop, non garantie"
        case .predicted: "Prévision"
        case .simulated: "Simulé"
        case .reconstructed: "Reconstruit"
        case .unavailable: "Indisponible"
        }
    }
}

struct SourcedValue: Equatable, Identifiable {
    let title: String
    /// nil quand la valeur manque : l'écran écrit alors « indisponible ».
    let value: Double?
    /// Heure enregistrée pour cette valeur, nil si inconnue : jamais déduite.
    let date: Date?
    /// Ce que cette heure désigne : « Mesure du », « Saisie du »… Vide sans heure.
    var dateRole = ""
    let status: DataStatus
    let source: String
    var id: String { title }

    static func missing(_ title: String, source: String) -> SourcedValue {
        SourcedValue(title: title, value: nil, date: nil, status: .unavailable, source: source)
    }
}

enum DataQuality {
    /// Au-delà, la prévision de Loop notée dans l'iPhone n'est plus montrée.
    static let forecastFreshness: TimeInterval = 15 * 60
    static let forecastHorizons = [30, 60, 120]
    /// Jours sur lesquels les périodes sans mesure sont listées, jusqu'à maintenant.
    static let gapDays = 14
    static let insulinTitle = "Insuline active"

    /// - Parameter suspect: périodes de capteur jugé suspect. La dernière mesure reste montrée, avec cette mention.
    static func lastSensor(_ readings: [GlucoseReading], now: Date, suspect: [DateInterval] = []) -> SourcedValue {
        let title = "Dernière mesure du capteur"
        guard let last = readings.filter({ $0.source.isSensor && $0.date <= now }).max(by: { $0.date < $1.date }) else {
            return .missing(title, source: "Aucune mesure du capteur enregistrée")
        }
        var source = last.source == .libre ? "Capteur, lu par LibreLinkUp" : "Capteur, lu dans Loop"
        if suspect.contains(where: { $0.contains(last.date) }) { source += ". Mesure d’une période de capteur jugé suspect" }
        return SourcedValue(title: title, value: last.mgdl, date: last.date, dateRole: "Mesure du", status: .observed,
                            source: source)
    }

    static func lastFinger(_ readings: [GlucoseReading], now: Date) -> SourcedValue {
        let title = "Dernière glycémie saisie"
        guard let last = readings.filter({ $0.source == .manual && $0.date <= now }).max(by: { $0.date < $1.date }) else {
            return .missing(title, source: "Aucune saisie")
        }
        return SourcedValue(title: title, value: last.mgdl, date: last.date, dateRole: "Mesure déclarée du",
                            status: .manual, source: "Saisie dans Gluciprote")
    }

    /// Insuline active : seulement la valeur que Loop donne. Sans Loop, rien n'est recalculé à sa place.
    /// - Parameter askedAt: instant où la valeur a été demandée à Loop, qui la calcule pour cet instant.
    static func insulinOnBoard(_ units: Double?, askedAt: Date? = nil) -> SourcedValue {
        guard let units, units.isFinite else { return .missing(insulinTitle, source: "Loop ne la donne pas") }
        return SourcedValue(title: insulinTitle, value: ActiveInsulinDisplay.shown(units), date: askedAt,
                            dateRole: askedAt == nil ? "" : "Demandée à Loop le", status: .computedByLoop,
                            source: "Calculée par Loop à partir des doses qu’il a notées")
    }

    /// Glycémie que Loop prévoit à 30, 60 et 120 minutes, seulement si sa courbe est récente.
    static func forecast(_ curve: (start: Date, interval: TimeInterval, mgdl: [Double])?, now: Date) -> [SourcedValue] {
        forecastHorizons.map { minutes in
            let title = "Dans \(minutes) minutes"
            guard let curve, curve.interval > 0, (0...forecastFreshness).contains(now.timeIntervalSince(curve.start)) else {
                return .missing(title, source: "Pas de prévision récente de Loop")
            }
            let target = now.addingTimeInterval(Double(minutes) * 60)
            let index = Int((target.timeIntervalSince(curve.start) / curve.interval).rounded())
            guard curve.mgdl.indices.contains(index), curve.mgdl[index].isFinite else {
                return .missing(title, source: "Hors de la courbe de Loop")
            }
            return SourcedValue(title: title, value: curve.mgdl[index], date: curve.start,
                                dateRole: "Courbe partie de la mesure du", status: .loopForecast,
                                source: "Courbe calculée par Loop")
        }
    }

    /// Période sans mesure du capteur.
    struct Gap: Equatable, Identifiable {
        let start: Date
        let end: Date
        /// Vrai : la période commence au bord de la fenêtre, son vrai début peut être plus ancien.
        let startsBeforeWindow: Bool
        /// Vrai : aucune mesure n'est encore revenue.
        let ongoing: Bool
        var id: Date { start }
    }

    /// Périodes de plus de 30 minutes sans mesure du capteur sur les `days` derniers jours, jusqu'à `now`, la plus
    /// récente d'abord. Les mesures sont prises telles qu'enregistrées : une période de capteur jugé suspect n'est
    /// pas une période sans mesure, elle est listée à part (`suspect`).
    static func gaps(_ readings: [GlucoseReading], now: Date, days: Int = gapDays) -> [Gap] {
        let window = DateInterval(start: now.addingTimeInterval(-Double(days) * 86_400), end: now)
        let dates = readings.filter { $0.source.isSensor && $0.date >= window.start && $0.date <= now }.map(\.date).sorted()
        return FollowUpStats.gaps(dates: dates, in: window).reversed().map {
            Gap(start: $0.start, end: $0.end, startsBeforeWindow: $0.start == window.start, ongoing: $0.end == now)
        }
    }

    /// Périodes de capteur jugé suspect qui touchent les `days` derniers jours, la plus récente d'abord.
    static func suspect(_ intervals: [DateInterval], now: Date, days: Int = gapDays) -> [DateInterval] {
        let start = now.addingTimeInterval(-Double(days) * 86_400)
        return intervals.filter { $0.end > start && $0.start <= now }.sorted { $0.start > $1.start }
    }
}
