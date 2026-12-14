import XCTest
@testable import GlucoprotKit

/// Montre : le repas de la plage en cours, tant qu'il n'est pas saisi, passe avant le repas suivant (point 42).
final class WatchCalendarTextTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private var settings: Settings {
        var settings = Settings()
        settings.mealTimes = [MealMoment.breakfast.rawValue: 6 * 60 + 45, MealMoment.lunch.rawValue: 12 * 60 + 26,
                              MealMoment.dinner.rawValue: 19 * 60 + 30]
        return settings
    }

    private func meal(_ at: Date, moment: MealMoment? = nil) -> Meal {
        var meal = Meal(date: at, items: [], bolus: 0); meal.moment = moment; return meal
    }

    /// Petit-déjeuner à 7:07, ni saisi ni bolusé : la montre ne dit pas « Déjeuner 12:26 ».
    func testBreakfastNotEnteredAt0707() {
        let now = date(11, 7, 7)
        let pending = MealSchedule.pendingMoment(settings: settings, meals: [], now: now, calendar: calendar)
        XCTAssertEqual(pending, .breakfast)
        let line = WatchCalendarFormat.secondLine(
            heartRate: nil, nextMeal: MealSchedule.nextMeal(settings: settings, meals: [], now: now, calendar: calendar),
            pendingMoment: pending, now: now, calendar: calendar)
        XCTAssertEqual(line, "☕️ Petit-déjeuner : pas de bolus")
        XCTAssertFalse(line.contains("Déjeuner 12:26"))
    }

    func testBreakfastEnteredShowsNextMeal() {
        let now = date(11, 7, 7)
        let meals = [meal(date(11, 6, 40), moment: .breakfast)]
        XCTAssertNil(MealSchedule.pendingMoment(settings: settings, meals: meals, now: now, calendar: calendar))
        let line = WatchCalendarFormat.secondLine(
            heartRate: nil, nextMeal: MealSchedule.nextMeal(settings: settings, meals: meals, now: now, calendar: calendar),
            pendingMoment: nil, now: now, calendar: calendar)
        XCTAssertEqual(line, "🍽️ Déjeuner 12:26")
    }

    /// Le petit-déjeuner de la veille ne compte pas, et loin de toute plage rien n'est en attente.
    func testYesterdayMealDoesNotCountAndNoRangeMeansNoPending() {
        let yesterday = [meal(date(10, 6, 40), moment: .breakfast)]
        XCTAssertEqual(MealSchedule.pendingMoment(settings: settings, meals: yesterday, now: date(11, 7, 7), calendar: calendar), .breakfast)
        XCTAssertNil(MealSchedule.pendingMoment(settings: settings, meals: [], now: date(11, 10, 0), calendar: calendar))
    }

    func testPulseKeepsPriority() {
        let now = date(11, 7, 7)
        let line = WatchCalendarFormat.secondLine(heartRate: (bpm: 72, at: now.addingTimeInterval(-60)), nextMeal: nil,
                                                  pendingMoment: .breakfast, now: now, calendar: calendar)
        XCTAssertEqual(line, "Pouls 72")
    }
}
