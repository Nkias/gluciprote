import Foundation

// GLUCIPROTE: repas du jour offerts à l'écran Loop et au Log (L6-T2). Lecture seule du Store : rien n'est modifié.

/// Un repas attendu aujourd'hui, d'après Configuration › Heures des repas.
public struct MealDaySlotInfo: Equatable, Sendable {
    public let name: String
    public let minutes: Int
}

/// Un repas saisi aujourd'hui et l'état de son insuline.
public struct MealDayEntryInfo: Equatable, Sendable {
    public enum Delivery: String, Sendable { case confirmed, sentUnconfirmed, pen, none }
    public let date: Date
    public let units: Double
    public let grams: Double
    public let delivery: Delivery
}

extension Glucoprot {
    /// Heures des repas principaux et repas saisis le jour de `now` (jamais ceux d'un autre jour).
    public func mealDayStatusFeed(now: Date, calendar: Calendar = .current)
        -> (slots: [MealDaySlotInfo], entries: [MealDayEntryInfo]) {
        let meals = store.meals
        let slots = MealSchedule.moments.compactMap { moment -> MealDaySlotInfo? in
            MealSchedule.minutes(moment, settings: store.settings, meals: meals, now: now, calendar: calendar)
                .map { MealDaySlotInfo(name: moment.label, minutes: $0) }
        }
        let entries = meals.filter { calendar.isDate($0.date, inSameDayAs: now) && $0.date <= now }
            .map(Self.mealDayEntry)
        return (slots, entries)
    }

    private static func mealDayEntry(_ meal: Meal) -> MealDayEntryInfo {
        let grams = meal.carbs.isFinite ? max(0, meal.carbs) : 0
        func entry(_ units: Double, _ delivery: MealDayEntryInfo.Delivery) -> MealDayEntryInfo {
            MealDayEntryInfo(date: meal.date, units: units, grams: grams, delivery: delivery)
        }
        if meal.loopDoseCancelled == true { return entry(0, .none) }
        if meal.byPen == true { return entry(max(0, meal.bolus), meal.bolus > 0 ? .pen : .none) }
        if meal.automaticEpisodeID != nil {
            if let delivered = meal.automaticDeliveredUnits { return entry(max(0, delivered), delivered > 0 ? .confirmed : .none) }
            return entry(max(0, meal.bolus), .sentUnconfirmed)
        }
        if let units = meal.enteredRequestUnits, units > 0 { return entry(units, .confirmed) }
        return entry(max(0, meal.bolus), meal.bolus > 0 ? .sentUnconfirmed : .none)
    }
}
