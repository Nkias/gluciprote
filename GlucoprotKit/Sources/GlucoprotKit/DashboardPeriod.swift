import Foundation

/// Période du Bilan et des Objectifs du Dashboard : Jour, Semaine, Mois, 3 mois.
enum DashboardPeriod: String, CaseIterable, Hashable {
    case day, week, month, quarter

    /// Libellé du sélecteur.
    var label: String {
        switch self {
        case .day: "Jour"
        case .week: "Semaine"
        case .month: "Mois"
        case .quarter: "3 mois"
        }
    }

    /// Nombre de jours civils couverts, le jour de `now` compris.
    var dayCount: Int {
        switch self {
        case .day: 1
        case .week: 7
        case .month: 30
        case .quarter: 90
        }
    }

    /// De minuit du premier jour couvert jusqu'à `now`.
    func interval(now: Date, calendar: Calendar) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: today) ?? today
        return DateInterval(start: start, end: max(now, start))
    }
}

/// Période affichée : le type de période et le nombre de périodes dont on a reculé (0 = la période en cours).
/// Logique pure : les sections reçoivent `anchor`, qui joue le rôle de « maintenant » pour la période affichée.
struct DashboardPeriodWindow: Equatable {
    var period: DashboardPeriod
    /// 0 : période en cours ; 1 : la précédente, etc. Jamais négatif.
    private(set) var offset: Int = 0

    init(period: DashboardPeriod, offset: Int = 0) {
        self.period = period
        self.offset = max(0, offset)
    }

    /// Vrai quand on regarde une période passée.
    var isPast: Bool { offset > 0 }
    /// La flèche droite est inactive sur la période en cours.
    var canGoForward: Bool { offset > 0 }

    func goingBack() -> DashboardPeriodWindow { DashboardPeriodWindow(period: period, offset: offset + 1) }
    func goingForward() -> DashboardPeriodWindow { DashboardPeriodWindow(period: period, offset: offset - 1) }

    /// Instant de référence : `now` pour la période en cours, sinon la dernière seconde du dernier jour de la
    /// période affichée.
    func anchor(now: Date, calendar: Calendar) -> Date {
        guard offset > 0 else { return now }
        let today = calendar.startOfDay(for: now)
        let lastDay = calendar.date(byAdding: .day, value: -offset * period.dayCount, to: today) ?? today
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
        return nextMidnight.addingTimeInterval(-1)
    }

    /// Bornes de la période affichée : de minuit du premier jour à `anchor`.
    func interval(now: Date, calendar: Calendar) -> DateInterval {
        period.interval(now: anchor(now: now, calendar: calendar), calendar: calendar)
    }

    /// Intitulé de la période affichée : « Aujourd'hui », « Hier », « lundi 14 déc. », « du 8 au 14 déc. ».
    func title(now: Date, calendar: Calendar) -> String {
        let interval = interval(now: now, calendar: calendar)
        if period == .day {
            if offset == 0 { return "Aujourd’hui" }
            if offset == 1 { return "Hier" }
            return Self.format("EEEE d MMM", interval.start, calendar)
        }
        let start = interval.start
        let end = calendar.startOfDay(for: interval.end)
        let sameMonth = calendar.isDate(start, equalTo: end, toGranularity: .month)
        let from = sameMonth ? Self.format("d", start, calendar) : Self.format("d MMM", start, calendar)
        return "du \(from) au \(Self.format("d MMM", end, calendar))"
    }

    private static func format(_ pattern: String, _ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
