import XCTest
@testable import GlucoprotKit

final class DashboardSummaryTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12))!

    private func day(_ back: Int, hour: Int = 8) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now))!)!
    }

    private func readings(days: Int, mgdl: Double = 120) -> [GlucoseReading] {
        (0..<days).map { GlucoseReading(date: day($0), mgdl: mgdl, source: .libre) }
    }

    private func make(_ period: DashboardPeriod, glucose: [GlucoseReading] = [], deliveries: [InsulinDelivery] = [],
                      meals: [Meal] = []) -> DashboardSummary {
        DashboardSummary.make(period: period, now: now, calendar: calendar, glucose: glucose,
                              deliveries: deliveries, meals: meals, settings: Settings())
    }

    private func meal(_ date: Date, carbs: Double, bolus: Double = 0) -> Meal {
        Meal(date: date, items: [MealItem(foodName: "Riz", quantity: 1, unit: "g", grams: 100, carbs: carbs, protein: 0,
                                          salt: 0, portions: 1, potassiumRich: false)], bolus: bolus)
    }

    private func dose(_ kind: InsulinDelivery.Kind, _ units: Double, back: Int) -> InsulinDelivery {
        InsulinDelivery(kind: kind, start: day(back), end: day(back).addingTimeInterval(300), units: units, unitsPerHour: 0)
    }

    func testIntervalBounds() {
        let today = calendar.startOfDay(for: now)
        for (period, days) in [(DashboardPeriod.day, 1), (.week, 7), (.month, 30), (.quarter, 90)] {
            let interval = period.interval(now: now, calendar: calendar)
            XCTAssertEqual(interval.start, calendar.date(byAdding: .day, value: -(days - 1), to: today))
            XCTAssertEqual(interval.end, now)
        }
    }

    func testNoDataGivesNilNotZero() {
        let s = make(.week)
        XCTAssertNil(s.zones)
        XCTAssertNil(s.timeInRange)
        XCTAssertNil(s.meanMgdl)
        XCTAssertNil(s.hypoCount)
        XCTAssertNil(s.gmi)
        XCTAssertNil(s.insulin)
        XCTAssertNil(s.carbs)
        XCTAssertEqual(s.mealCount, 0)
    }

    func testGMIAbsentAt13DaysPresentAt14() {
        XCTAssertNil(make(.month, glucose: readings(days: 13)).gmi)
        let gmi = make(.month, glucose: readings(days: 14)).gmi
        XCTAssertEqual(gmi ?? 0, 3.31 + 0.02392 * 120, accuracy: 0.0001)
    }

    func testZonesMeanAndHypos() {
        let g = [GlucoseReading(date: day(0, hour: 8), mgdl: 60, source: .libre),
                 GlucoseReading(date: day(0, hour: 9), mgdl: 100, source: .libre),
                 GlucoseReading(date: day(0, hour: 10), mgdl: 200, source: .libre),
                 GlucoseReading(date: day(0, hour: 11), mgdl: 100, source: .libre)]
        let s = make(.day, glucose: g)
        XCTAssertEqual(s.timeInRange, 50)
        XCTAssertEqual(s.meanMgdl, 115)
        XCTAssertEqual(s.hypoCount, 1)
        XCTAssertEqual(s.zones, [0, 25, 50, 25, 0])
    }

    func testInsulinDayTotalVersusWeekAverage() {
        let d = [dose(.bolus, 6, back: 0), dose(.basal, 14, back: 0), dose(.bolus, 10, back: 1), dose(.basal, 10, back: 1)]
        let dayInsulin = make(.day, deliveries: d).insulin
        XCTAssertEqual(dayInsulin?.units, 20)
        XCTAssertEqual(dayInsulin?.isDailyAverage, false)
        XCTAssertEqual(dayInsulin?.bolusShare ?? 0, 30, accuracy: 0.001)
        let week = make(.week, deliveries: d).insulin
        XCTAssertEqual(week?.units ?? 0, 40.0 / 7, accuracy: 0.001)
        XCTAssertEqual(week?.bolusShare ?? 0, 40, accuracy: 0.001)
        XCTAssertEqual(week?.basalShare ?? 0, 60, accuracy: 0.001)
        XCTAssertEqual(week?.isDailyAverage, true)
    }

    func testInsulinAverageDividesByElapsedDaysOfPeriod() {
        let d = [dose(.bolus, 20, back: 0), dose(.bolus, 20, back: 1)]
        XCTAssertEqual(make(.week, deliveries: d).insulin?.units ?? 0, 5.7, accuracy: 0.05)
    }

    func testActiveCarbsUnavailableIsNilNotZero() {
        XCTAssertNil(DashboardNowSection.activeCarbs(meals: [], at: now))
        let old = meal(now.addingTimeInterval(-86_400), carbs: 40)
        XCTAssertEqual(DashboardNowSection.activeCarbs(meals: [old], at: now) ?? -1, 0, accuracy: 0.001)
        let recent = meal(now.addingTimeInterval(-600), carbs: 40)
        XCTAssertGreaterThan(DashboardNowSection.activeCarbs(meals: [recent], at: now) ?? 0, 0)
    }

    func testInsulinWithoutLoopHasNoBasalShare() {
        let s = make(.day, meals: [meal(day(0), carbs: 40, bolus: 4)])
        XCTAssertEqual(s.insulin?.units, 4)
        XCTAssertNil(s.insulin?.basalShare)
    }

    func testCarbsAndMealsOnPeriodOnly() {
        let meals = [meal(day(0), carbs: 40), meal(day(1), carbs: 60), meal(day(20), carbs: 99)]
        XCTAssertEqual(make(.day, meals: meals).mealCount, 1)
        let week = make(.week, meals: meals)
        XCTAssertEqual(week.mealCount, 2)
        XCTAssertEqual(week.carbs, 100)
    }
}
