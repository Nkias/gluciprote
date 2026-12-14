import Foundation

/// Chiffres alimentaires du Dashboard de Gluciprote seule pour une période. Jour : le total du jour.
/// Autres périodes : la moyenne par jour où au moins un repas est saisi. Une valeur inconnue vaut nil, jamais 0.
struct DashboardFoodFacts: Equatable {
    let protein: Double?
    let carbs: Double?
    let fat: Double?
    let fiber: Double?
    let salt: Double?
    let meat: Double?
    let dairy: Double?
    let cheese: Double?
    let fruit: Double?
    let vegetables: Double?
    /// Jours comptés (jours avec au moins un repas).
    let days: Int

    static func make(period: DashboardPeriod, now: Date, calendar: Calendar, meals: [Meal]) -> DashboardFoodFacts {
        let interval = period.interval(now: now, calendar: calendar)
        let byDay = Dictionary(grouping: meals.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
        let totals = byDay.values.map { DayTotals(meals: $0) }
        func mean(_ value: (DayTotals) -> Double?) -> Double? {
            let known = totals.compactMap(value)
            return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        }
        return DashboardFoodFacts(
            protein: mean { $0.protein }, carbs: mean { $0.carbs },
            fat: mean { $0.hasUnknownFat ? nil : $0.fat }, fiber: mean { $0.hasUnknownLipids ? nil : $0.fiber },
            salt: mean { $0.salt }, meat: mean { $0.meatGrams }, dairy: mean { $0.dairyPortions },
            cheese: mean { $0.cheesePortions }, fruit: mean { $0.fruitPortions }, vegetables: mean { $0.vegetablePortions },
            days: totals.count)
    }

    /// Calories restantes du jour : objectif moins calories mangées. nil si l'objectif ou une calorie est inconnu.
    static func caloriesLeft(goal: Double?, meals: [Meal], now: Date, calendar: Calendar) -> Double? {
        guard let goal, let eaten = eatenToday(meals: meals, now: now, calendar: calendar) else { return nil }
        return goal - eaten
    }

    /// Calories mangées aujourd'hui ; nil si un aliment n'a pas de calories connues.
    static func eatenToday(meals: [Meal], now: Date, calendar: Calendar) -> Double? {
        let totals = DayTotals(meals: meals.filter { calendar.isDate($0.date, inSameDayAs: now) })
        return totals.hasUnknownKcal ? nil : totals.kcal
    }
}
