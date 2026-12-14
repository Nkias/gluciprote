import XCTest
@testable import GlucoprotKit

final class NextMealForecastTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15))!

    private func settings() -> Settings {
        var s = Settings()
        s.carbRatio = 10
        return s
    }

    private func forecast(hours: Int = 3, value: Double = 120) -> [GlucoseForecast.Point] {
        (0...(hours * 12)).map { GlucoseForecast.Point(date: now.addingTimeInterval(Double($0) * 300), value: value) }
    }

    private let habits = [PreBolusHabit(moment: .lunch, minutes: 12 * 60, estimatedCarbs: 50),
                          PreBolusHabit(moment: .dinner, minutes: 19 * 60, estimatedCarbs: 60)]

    func testChoicesAreNextOccurrencesSortedAndSkippedExcluded() {
        let skipped = ExpectedMealInfo(moment: .dinner, start: calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 19))!,
                                       carbs: 60, usualRise: 0, knownMeals: 40, insufficientHistory: false, manual: false,
                                       doses: [], skipped: true)
        var list = NextMealForecast.choices(habits: habits, expected: [], meals: [], settings: settings(), now: now, calendar: calendar)
        XCTAssertEqual(list.map(\.moment), [.dinner, .lunch])
        XCTAssertEqual(list[1].time, calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        list = NextMealForecast.choices(habits: habits, expected: [skipped], meals: [], settings: settings(), now: now, calendar: calendar)
        XCTAssertEqual(list.map(\.moment), [.lunch])
    }

    func testCurveWithDoseStaysBelowCurveWithoutDose() throws {
        let meal = NextMealChoice(moment: .dinner, time: now.addingTimeInterval(3600), carbs: 60, plannedUnits: nil)
        let result = NextMealForecast.make(meal: meal, forecast: forecast(), settings: settings(), calendar: calendar)
        let curves = try XCTUnwrap(result.curves)
        XCTAssertEqual(curves.withDose.count, 37)
        XCTAssertEqual(curves.withDose.first?.value, curves.withoutDose.first?.value)
        XCTAssertLessThan(try XCTUnwrap(curves.withDose.last).value, try XCTUnwrap(curves.withoutDose.last).value)
        XCTAssertFalse(result.approximateGap)
    }

    func testRatioAndDoseOfMealHour() {
        var s = settings()
        s.carbRatioSegments = [CarbRatioSegment(startMinutes: 18 * 60, grams: 6)]
        let meal = NextMealChoice(moment: .dinner, time: calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 19))!,
                                  carbs: 60, plannedUnits: nil)
        let result = NextMealForecast.make(meal: meal, forecast: forecast(), settings: s, calendar: calendar)
        XCTAssertEqual(result.carbRatio, 6)
        XCTAssertEqual(result.usualUnits ?? 0, 10, accuracy: 1e-9)
        XCTAssertTrue(result.approximateGap)
        XCTAssertTrue(result.sentence.contains("Dose habituelle : 10 U"))
    }

    func testMissingForecastGivesNoCurvesAndNoSentence() {
        let meal = NextMealChoice(moment: .dinner, time: now.addingTimeInterval(3600), carbs: 60, plannedUnits: 6)
        XCTAssertNil(NextMealForecast.make(meal: meal, forecast: [], settings: settings(), calendar: calendar).curves)
        XCTAssertNil(ForecastSentence.inThreeHours(points: [], now: now, unit: .mgdl))
        XCTAssertNil(ForecastSentence.inThreeHours(points: forecast(hours: 1), now: now, unit: .mgdl))
        XCTAssertEqual(ForecastSentence.inThreeHours(points: forecast(), now: now, unit: .mgdl),
                       "Dans 3 h : 120 mg/dL attendus (120 à 120).")
    }
}
