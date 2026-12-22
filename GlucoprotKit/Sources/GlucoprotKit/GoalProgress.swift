import Foundation

/// État d'un objectif sur la période du Dashboard. Fonctions pures : instant et calendrier sont passés en paramètres.
/// Une valeur inconnue vaut nil, jamais 0. Tous les seuils viennent de `Settings` et `NutritionGoals`.
struct GoalProgress: Equatable, Identifiable {
    enum Kind: String, CaseIterable {
        case timeInRange, timeBelow, protein, calories, fat, satFat, fiber, salt, weight
    }

    /// Sens de l'objectif : à atteindre (au moins) ou à ne pas dépasser (au plus).
    enum Direction: Equatable { case atLeast, atMost }

    /// Jour : atteint ou pas encore (ou inconnu). Autres périodes : lire `daysReached` et `daysCounted`.
    enum DayState: Equatable { case reached, notYet, unknown }

    let kind: Kind
    let direction: Direction
    /// Valeur visée (pourcentage, grammes, kcal ou kg) ; nil si elle n'est pas définie (calories sans profil, poids cible absent).
    let target: Double?
    /// Jour : valeur du jour. Autres périodes : moyenne par jour compté. Poids : dernière pesée. nil si inconnue.
    let average: Double?
    /// Jours où l'objectif est atteint, sur `daysCounted` jours dont la valeur est connue.
    let daysReached: Int
    let daysCounted: Int
    let isDay: Bool

    var id: Kind { kind }

    var dayState: DayState {
        guard daysCounted > 0 else { return .unknown }
        return daysReached > 0 ? .reached : .notYet
    }

    /// Objectifs affichés selon le mode : avec Loop, glycémie et nutriments ; Gluciprote seule : en plus sel et poids.
    static func kinds(loopActive: Bool) -> [Kind] {
        let common: [Kind] = [.timeInRange, .timeBelow, .protein, .calories, .fat, .satFat, .fiber]
        return loopActive ? common : common + [.salt, .weight]
    }

    static func make(period: DashboardPeriod, loopActive: Bool, now: Date, calendar: Calendar, glucose: [GlucoseReading],
                     meals: [Meal], weights: [WeightEntry], settings: Settings) -> [GoalProgress] {
        let interval = period.interval(now: now, calendar: calendar)
        let readings = settings.trustedReadings(glucose).filter { $0.source.isSensor && interval.contains($0.date) }
        let readingsByDay = Dictionary(grouping: readings) { calendar.startOfDay(for: $0.date) }
        let mealsByDay = Dictionary(grouping: meals.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
        let isDay = period == .day
        return kinds(loopActive: loopActive).map { kind in
            if kind == .weight {
                return weight(isDay: isDay, now: now, weights: weights, settings: settings)
            }
            let target = target(kind, settings: settings, now: now)
            let direction = direction(kind)
            let values = kind.isGlucose
                ? readingsByDay.values.map { glucoseValue(kind, $0) }
                : mealsByDay.values.map { nutrientValue(kind, $0) }
            let known = values.compactMap { $0 }
            let reached = target.map { goal in known.filter { meets($0, goal: goal, kind: kind, direction: direction) }.count } ?? 0
            let counted = target == nil ? 0 : known.count
            let mean = known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
            return GoalProgress(kind: kind, direction: direction, target: target, average: mean,
                                daysReached: reached, daysCounted: counted, isDay: isDay)
        }
    }

    /// Total du jour ; nil si un aliment n'a pas la donnée (le total serait un minimum, donc inexact).
    private static func nutrientValue(_ kind: Kind, _ meals: [Meal]) -> Double? {
        let totals = DayTotals(meals: meals)
        switch kind {
        case .protein: return totals.protein
        case .salt: return totals.salt
        case .calories: return totals.hasUnknownKcal ? nil : totals.kcal
        case .fat: return totals.hasUnknownFat ? nil : totals.fat
        case .satFat: return totals.hasUnknownLipids ? nil : totals.satFat
        case .fiber: return totals.hasUnknownLipids ? nil : totals.fiber
        default: return nil
        }
    }

    private static func glucoseValue(_ kind: Kind, _ readings: [GlucoseReading]) -> Double? {
        guard !readings.isEmpty else { return nil }
        let zones = MedicalExport.zones(readings.map(\.mgdl))
        return kind == .timeInRange ? zones[2] : zones[0] + zones[1]
    }

    private static func target(_ kind: Kind, settings: Settings, now: Date) -> Double? {
        switch kind {
        case .timeInRange: return settings.timeInRangeGoal
        case .timeBelow: return settings.timeBelowMax
        case .protein: return settings.proteinGoal
        case .calories: return NutritionGoals.calorieGoal(settings, now: now)
        case .fat: return NutritionGoals.fatMax(settings, now: now)
        case .satFat: return NutritionGoals.satFatMax(settings, now: now)
        case .fiber: return NutritionGoals.fiberGoal(settings)
        case .salt: return settings.saltMax
        case .weight: return settings.targetWeightKg > 0 ? settings.targetWeightKg : nil
        }
    }

    private static func direction(_ kind: Kind) -> Direction {
        switch kind {
        case .timeInRange, .fiber: .atLeast
        default: .atMost
        }
    }

    /// Le temps sous le seuil d'hypo doit rester strictement sous le plafond ; les autres limites s'atteignent à égalité.
    private static func meets(_ value: Double, goal: Double, kind: Kind, direction: Direction) -> Bool {
        if kind == .timeBelow { return value < goal }
        return direction == .atLeast ? value >= goal : value <= goal
    }

    /// Poids : dernière pesée connue à l'instant donné ; atteint quand elle est au plus égale au poids cible.
    private static func weight(isDay: Bool, now: Date, weights: [WeightEntry], settings: Settings) -> GoalProgress {
        let target = target(.weight, settings: settings, now: now)
        let latest = weights.filter { $0.date <= now }.max { $0.date < $1.date }?.kg
        let known = target != nil && latest != nil
        let reached = known && latest! <= target!
        return GoalProgress(kind: .weight, direction: .atMost, target: target, average: latest,
                            daysReached: reached ? 1 : 0, daysCounted: known ? 1 : 0, isDay: isDay)
    }
}

private extension GoalProgress.Kind {
    var isGlucose: Bool { self == .timeInRange || self == .timeBelow }
}
