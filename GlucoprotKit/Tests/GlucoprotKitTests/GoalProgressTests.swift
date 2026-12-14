import XCTest
@testable import GlucoprotKit

final class GoalProgressTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12))!

    private func day(_ back: Int, hour: Int = 8) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now))!)!
    }

    private func meal(_ date: Date, protein: Double = 20, kcal: Double? = 500, fiber: Double? = 10) -> Meal {
        var item = MealItem(foodName: "Riz", quantity: 1, unit: "g", grams: 100, carbs: 50, protein: protein,
                            salt: 1, portions: 1, potassiumRich: false)
        item.kcal = kcal
        item.fiber = fiber
        item.satFat = 2
        item.fat = 10
        return Meal(date: date, items: [item], bolus: 0)
    }

    private func make(_ period: DashboardPeriod = .week, loop: Bool = true, glucose: [GlucoseReading] = [],
                      meals: [Meal] = [], weights: [WeightEntry] = [], settings: Settings = Settings()) -> [GoalProgress.Kind: GoalProgress] {
        let list = GoalProgress.make(period: period, loopActive: loop, now: now, calendar: calendar, glucose: glucose,
                                     meals: meals, weights: weights, settings: settings)
        return Dictionary(uniqueKeysWithValues: list.map { ($0.kind, $0) })
    }

    func testKindsByMode() {
        XCTAssertEqual(GoalProgress.kinds(loopActive: true).count, 7)
        XCTAssertEqual(Array(GoalProgress.kinds(loopActive: false).suffix(2)), [.salt, .weight])
    }

    func testChangedSettingChangesResult() {
        let meals = [meal(day(0), protein: 50)]
        var settings = Settings()
        settings.proteinGoal = 60
        XCTAssertEqual(make(.day, meals: meals, settings: settings)[.protein]?.dayState, .reached)
        settings.proteinGoal = 40
        XCTAssertEqual(make(.day, meals: meals, settings: settings)[.protein]?.dayState, .notYet)
        settings.fiberGoal = 5
        XCTAssertEqual(make(.day, meals: meals, settings: settings)[.fiber]?.dayState, .reached)
        settings.fiberGoal = 50
        XCTAssertEqual(make(.day, meals: meals, settings: settings)[.fiber]?.dayState, .notYet)
    }

    func testTimeInRangeThreshold() {
        let readings = (0..<3).map { GlucoseReading(date: day(0, hour: $0), mgdl: 120, source: .libre) }
            + [GlucoseReading(date: day(0, hour: 4), mgdl: 300, source: .libre)]
        var settings = Settings()
        settings.timeInRangeGoal = 70
        XCTAssertEqual(make(.day, glucose: readings, settings: settings)[.timeInRange]?.dayState, .reached)
        settings.timeInRangeGoal = 90
        XCTAssertEqual(make(.day, glucose: readings, settings: settings)[.timeInRange]?.dayState, .notYet)
    }

    func testDayWithoutMealIsUnknownNotZero() {
        let goals = make(.day)
        XCTAssertNil(goals[.protein]?.average)
        XCTAssertEqual(goals[.protein]?.dayState, .unknown)
        XCTAssertEqual(goals[.protein]?.daysCounted, 0)
    }

    func testPartialPeriodCountsOnlyDaysWithData() {
        let meals = [meal(day(0), protein: 20), meal(day(2), protein: 100)]
        let protein = make(.month, meals: meals)[.protein]
        XCTAssertEqual(protein?.daysCounted, 2)
        XCTAssertEqual(protein?.daysReached, 1)
        XCTAssertEqual(protein?.average, 60)
    }

    func testUnknownKcalIsNil() {
        let goals = make(.day, meals: [meal(day(0), kcal: nil)])
        XCTAssertNil(goals[.calories]?.average)
    }

    func testWeightOnlyWithoutLoopAndLatestEntry() {
        XCTAssertNil(make(loop: true)[.weight])
        var settings = Settings()
        settings.targetWeightKg = 70.5
        let weights = [WeightEntry(date: day(5), kg: 75), WeightEntry(date: day(1), kg: 70)]
        let weight = make(loop: false, weights: weights, settings: settings)[.weight]
        XCTAssertEqual(weight?.average, 70)
        XCTAssertEqual(weight?.dayState, .reached)
        XCTAssertEqual(make(loop: false, settings: settings)[.weight]?.dayState, .unknown)
    }
}
