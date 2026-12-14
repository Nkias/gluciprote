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
