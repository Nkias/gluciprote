import Foundation

/// Suivi sur 14, 30 et 90 jours (V106, lot HI). Logique pure, lecture seule : rien ici ne sert à une dose ni à
/// une alerte. Les jours sont des jours civils entiers, celui en cours exclu.
///
/// Les indicateurs sont ceux que l'application calcule déjà (`MedicalExport.zones`, moyenne et écart type du
/// rapport médical), sur les mêmes mesures et avec les mêmes cibles : rien n'est recalculé autrement.
struct FollowUpStats: Equatable {
    static let periods = [14, 30, 90]
    /// Durée couverte par une mesure, au plus : le capteur en donne une toutes les 5 minutes (288 par jour).
    static let slot: TimeInterval = 5 * 60
    /// Part du temps couverte à partir de laquelle la période n'est plus annoncée comme partielle (repère usuel
    /// des comptes rendus de capteur : au moins 70 % des mesures attendues).
    static let sufficientCoverage = 0.70
    /// Au-delà de cet écart entre deux mesures, la période est listée comme manquante.
    static let gapThreshold: TimeInterval = 30 * 60

    enum Status: Equatable { case noData, partial, sufficient }

    let days: Int
    /// Du premier minuit couvert au minuit d'aujourd'hui.
    let interval: DateInterval
    let status: Status
    /// Part du temps de la période couverte par des mesures retenues, de 0 à 1.
    let coverage: Double
    let daysWithData: Int
    /// Mesures retenues : celles du capteur, hors périodes de capteur jugé suspect.
    let readingCount: Int
    /// Provenance des mesures retenues.
    let fromLoop: Int
    let fromLibreLinkUp: Int
    /// Temps de capteur jugé suspect à l'intérieur de la période : ses mesures sont écartées.
    let suspectExcluded: TimeInterval
    let firstReading: Date?
    let lastReading: Date?
    let missing: [DateInterval]
    /// Temps sous 70, de 70 à 180 et au-dessus de 180 mg/dL, en %. nil sans mesure : jamais 0 à la place.
    let below: Double?
    let inRange: Double?
    let above: Double?
    let meanMgdl: Double?
    /// Coefficient de variation en %. nil avec moins de deux mesures.
    let variation: Double?

    static func interval(days: Int, now: Date, calendar: Calendar) -> DateInterval {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -days, to: end) ?? end
        return DateInterval(start: start, end: end)
    }

    /// - Parameters:
    ///   - readings: mesures telles qu'enregistrées. Les mesures au doigt sont ignorées : ces chiffres portent sur
    ///     le capteur seul.
    ///   - suspect: périodes de capteur jugé suspect ; leurs mesures sont écartées et le temps écarté est rendu.
    static func make(days: Int, now: Date, calendar: Calendar, readings: [GlucoseReading],
                     suspect: [DateInterval] = []) -> FollowUpStats {
        let interval = interval(days: days, now: now, calendar: calendar)
        let kept = SensorDoubt.trusted(readings, excluding: suspect)
            .filter { $0.source.isSensor && $0.mgdl.isFinite && $0.mgdl > 0 && $0.date >= interval.start && $0.date < interval.end }
            .sorted { $0.date < $1.date }
        let dates = kept.map(\.date)
        let coverage = coverage(dates: dates, in: interval)
        let values = kept.map(\.mgdl)
        let count = Double(values.count)
        let mean = values.isEmpty ? nil : values.reduce(0, +) / count
        var variation: Double?
        if let mean, values.count > 1 {
            let squares = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            variation = (squares / count).squareRoot() / mean * 100
        }
        // Mêmes zones que le tableau de bord et le rapport : < 54, 54 à 70, 70 à 180, 180 à 250, > 250.
        let zones = values.isEmpty ? nil : MedicalExport.zones(values)
        return FollowUpStats(
            days: days, interval: interval,
            status: values.isEmpty ? .noData : coverage >= sufficientCoverage ? .sufficient : .partial,
            coverage: coverage, daysWithData: dayCount(dates: dates, calendar: calendar),
            readingCount: kept.count, fromLoop: kept.filter { $0.source == .loop }.count,
            fromLibreLinkUp: kept.filter { $0.source == .libre }.count,
            suspectExcluded: SensorDoubt.excludedDuration(in: interval, intervals: suspect),
            firstReading: dates.first, lastReading: dates.last,
            missing: gaps(dates: dates, in: interval),
            below: zones.map { $0[0] + $0[1] }, inRange: zones.map { $0[2] }, above: zones.map { $0[3] + $0[4] },
            meanMgdl: mean, variation: variation)
    }

    /// Part du temps couverte : chaque mesure couvre le temps jusqu'à la suivante, dans la limite de 5 minutes.
    /// Des mesures plus serrées ne comptent donc pas plusieurs fois. Un léger décalage d'horloge ne retire rien.
    /// `dates` est triée et comprise dans l'intervalle.
    static func coverage(dates: [Date], in interval: DateInterval) -> Double {
        guard interval.duration > 0, !dates.isEmpty else { return 0 }
        var covered: TimeInterval = 0
        for (date, next) in zip(dates, dates.dropFirst() + [interval.end]) {
            covered += min(max(0, next.timeIntervalSince(date)), slot)
        }
        return min(1, covered / interval.duration)
    }

    /// Nombre de jours civils qui ont au moins une mesure. `dates` est triée : le calendrier n'est consulté qu'une
    /// fois par jour, pas une fois par mesure.
    static func dayCount(dates: [Date], calendar: Calendar) -> Int {
        var count = 0
        var nextDay = Date.distantPast
        for date in dates where date >= nextDay {
            count += 1
            let start = calendar.startOfDay(for: date)
            nextDay = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        }
        return count
    }

    /// Périodes sans mesure, bords de l'intervalle compris. `dates` est triée.
    static func gaps(dates: [Date], in interval: DateInterval) -> [DateInterval] {
        var result: [DateInterval] = []
        var previous = interval.start
        for date in dates + [interval.end] {
            if date.timeIntervalSince(previous) > gapThreshold { result.append(DateInterval(start: previous, end: date)) }
            previous = max(previous, date)
        }
        return result
    }

    /// Couverture en pourcentage entier, arrondie vers le bas : 99,9 % s'écrit 99 %, jamais 100 %.
    var coveragePercent: Int { Int((coverage * 100).rounded(.down)) }

    var statusText: String {
        switch status {
        case .noData: "Aucune mesure du capteur sur la période."
        case .partial: "Période partielle : les mesures ne couvrent que \(coveragePercent) % du temps. Les chiffres ne portent que sur les mesures présentes."
        case .sufficient: "Les mesures couvrent \(coveragePercent) % du temps de la période."
        }
    }

    /// D'où viennent les mesures retenues ; nil sans mesure.
    var provenanceText: String? {
        var parts: [String] = []
        if fromLoop > 0 { parts.append("capteur lu dans Loop (\(Self.measures(fromLoop)))") }
        if fromLibreLinkUp > 0 { parts.append("capteur lu par LibreLinkUp (\(Self.measures(fromLibreLinkUp)))") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// « 1 mesure », « 2 016 mesures » : écrit à la française, pour qu'un nombre ne se lise pas comme une année.
    static func measures(_ count: Int) -> String {
        count == 1 ? "1 mesure" : "\(count.formatted(.number.locale(Locale(identifier: "fr_FR")))) mesures"
    }

    /// Phrase qui dit le temps de capteur écarté ; nil si aucune période suspecte ne touche la période.
    var suspectText: String? {
        guard suspectExcluded > 0 else { return nil }
        return "Capteur jugé suspect : les mesures de \(MedicalExport.duration(minutes: suspectExcluded / 60)) sont écartées de ces chiffres."
    }
}

/// Tableau qui met les trois périodes côte à côte. Texte pur : une valeur absente s'écrit « indisponible »,
/// une période partielle est nommée dans son titre de colonne.
enum FollowUpTable {
    struct Row: Equatable {
        let title: String
        let cells: [String]
    }

    static let missing = "indisponible"

    /// La cible des chiffres dans l'unité de l'utilisateur : « de 70 à 180 mg/dL », « de 0,70 à 1,80 g/L ».
    static func target(_ unit: GlucoseUnit) -> String {
        func value(_ mgdl: Double) -> String { MedicalExport.fr(mgdl * unit.fromMgdl, unit.fractionDigits) }
        return "de \(value(70)) à \(value(180)) \(unit.label)"
    }

    /// Titre de colonne : « 14 j », « 90 j, partielle » ou « 30 j, aucune mesure ».
    static func header(_ stats: FollowUpStats) -> String {
        switch stats.status {
        case .sufficient: "\(stats.days) j"
        case .partial: "\(stats.days) j, partielle"
        case .noData: "\(stats.days) j, aucune mesure"
        }
    }

    static func rows(_ periods: [FollowUpStats], unit: GlucoseUnit) -> [Row] {
        func percent(_ value: Double?, _ digits: Int) -> String {
            value.map { "\(MedicalExport.fr($0, digits)) %" } ?? missing
        }
        return [
            Row(title: "Couverture", cells: periods.map { "\($0.coveragePercent) %" }),
            Row(title: "Dans la cible", cells: periods.map { percent($0.inRange, 0) }),
            Row(title: "Sous la cible", cells: periods.map { percent($0.below, 1) }),
            Row(title: "Au-dessus", cells: periods.map { percent($0.above, 0) }),
            Row(title: "Moyenne (\(unit.label))", cells: periods.map { stats in
                stats.meanMgdl.map { MedicalExport.fr($0 * unit.fromMgdl, unit.fractionDigits) } ?? missing
            }),
            Row(title: "Variabilité (CV)", cells: periods.map { percent($0.variation, 0) }),
        ]
    }
}
