import XCTest
@testable import GlucoprotKit

final class DashboardFoodFactsTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12))!

    private func meal(back: Int, protein: Double, kcal: Double?) -> Meal {
        let date = calendar.date(byAdding: .day, value: -back, to: now)!
        var item = MealItem(foodName: "Poulet", quantity: 100, unit: "g", grams: 100, carbs: 0, protein: protein,
                            salt: 1, portions: 1, potassiumRich: false)
        item.kcal = kcal
        return Meal(date: date, items: [item], bolus: 0)
    }

    func testNoMealGivesUnknown() {
        let facts = DashboardFoodFacts.make(period: .week, now: now, calendar: calendar, meals: [])
        XCTAssertNil(facts.protein)
        XCTAssertEqual(facts.days, 0)
    }

    func testMeanPerDayWithMeals() {
        let meals = [meal(back: 0, protein: 20, kcal: 300), meal(back: 1, protein: 40, kcal: 400)]
        let facts = DashboardFoodFacts.make(period: .week, now: now, calendar: calendar, meals: meals)
        XCTAssertEqual(facts.protein, 30)
        XCTAssertEqual(facts.days, 2)
    }

    func testCaloriesLeftUnknownWhenKcalMissing() {
        XCTAssertNil(DashboardFoodFacts.caloriesLeft(goal: 1800, meals: [meal(back: 0, protein: 1, kcal: nil)], now: now, calendar: calendar))
        XCTAssertEqual(DashboardFoodFacts.caloriesLeft(goal: 1800, meals: [meal(back: 0, protein: 1, kcal: 300)], now: now, calendar: calendar), 1500)
        XCTAssertNil(DashboardFoodFacts.caloriesLeft(goal: nil, meals: [], now: now, calendar: calendar))
    }
}
