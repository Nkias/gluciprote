import XCTest
@testable import GlucoprotKit

/// Capteur suspect (V103). Toutes les valeurs sont fictives.
final class SensorDoubtTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: hour, minute: minute))!
    }

    private func reading(_ date: Date, _ mgdl: Double, _ source: GlucoseReading.Source = .loop) -> GlucoseReading {
        GlucoseReading(date: date, mgdl: mgdl, source: source)
    }

    private func suspect(_ from: Int, _ to: Int) -> DateInterval { DateInterval(start: at(from), end: at(to)) }

    func testOnlySensorReadingsAreExcluded() {
        let readings = [reading(at(8), 100), reading(at(10), 50), reading(at(10, 5), 90, .manual), reading(at(12), 120)]
        let kept = SensorDoubt.trusted(readings, excluding: [suspect(9, 11)])
        XCTAssertEqual(kept.map(\.mgdl), [100, 90, 120])
        XCTAssertEqual(SensorDoubt.trusted(readings, excluding: []), readings)
    }

    func testExcludedDurationMergesAndClips() {
        let day = suspect(8, 20)
        XCTAssertEqual(SensorDoubt.excludedDuration(in: day, intervals: [suspect(6, 9), suspect(10, 12), suspect(11, 13)]), 4 * 3600)
        XCTAssertEqual(SensorDoubt.excludedDuration(in: day, intervals: [suspect(2, 3)]), 0)
    }

    func testStatisticsIgnoreSuspectPeriod() {
        var settings = Settings()
        settings.suspectIntervals = [suspect(9, 11)]
        let glucose = [reading(at(8), 100), reading(at(10), 40)]
        let summary = DashboardSummary.make(period: .day, now: at(12), calendar: calendar, glucose: glucose,
                                            deliveries: [], meals: [], settings: settings)
        XCTAssertEqual(summary.timeInRange, 100)
        XCTAssertEqual(summary.hypoCount, 0)
        XCTAssertEqual(DashboardSummary.dayTimeInRange(now: at(12), calendar: calendar, glucose: glucose,
                                                       excluding: settings.suspectIntervals), 100)
        let goals = GoalProgress.make(period: .day, loopActive: true, now: at(12), calendar: calendar, glucose: glucose,
                                      meals: [], weights: [], settings: settings)
        XCTAssertEqual(goals.first { $0.kind == .timeInRange }?.average, 100)
    }

    func testSettingsKeepSuspectPeriodsAndDecodeWithout() throws {
        var settings = Settings()
        settings.suspectIntervals = [suspect(9, 11)]
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data).suspectIntervals, [suspect(9, 11)])
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)).suspectIntervals, [])
    }

    func testComparisonUsesNearestSensorReading() {
        let readings = [reading(at(10), 100, .manual), reading(at(9, 52), 150), reading(at(10, 3), 120),
                        reading(at(14), 80, .manual), reading(at(14, 11), 80)]
        let comparisons = SensorDoubt.comparisons(readings)
        XCTAssertEqual(comparisons.map(\.finger.mgdl), [80, 100])
        XCTAssertNil(comparisons[0].sensor, "à plus de 10 minutes")
        XCTAssertNil(comparisons[0].difference)
        XCTAssertNil(comparisons[0].percent)
        XCTAssertEqual(comparisons[1].difference, 20)
        XCTAssertEqual(comparisons[1].percent, 20)
        XCTAssertEqual(comparisons[1].delay, 180)
    }
}
