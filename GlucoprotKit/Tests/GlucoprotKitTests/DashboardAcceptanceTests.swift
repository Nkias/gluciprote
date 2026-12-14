import XCTest
@testable import GlucoprotKit

final class DashboardAcceptanceTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }

    func testForecastWindowIncludesExactlyThreeHoursOfSensorHistory() {
        let readings = [-181, -180, -60, 0, 1].map { minute in
            GlucoseReading(date: now.addingTimeInterval(Double(minute) * 60), mgdl: 120, source: .libre)
        }
        let points = ForecastWindow.pastPoints(Array(readings.reversed()), now: now, unit: .mgdl)
        XCTAssertEqual(ForecastWindow.pastHours, 3)
        XCTAssertEqual(ForecastWindow.futureHours, 3)
        XCTAssertEqual(points.map(\.date), [-180, -60, 0].map { now.addingTimeInterval(Double($0) * 60) })
    }

    func testStandaloneModeWithoutGlucoseKeepsUnknownValues() {
        let summary = DashboardSummary.make(period: .day, now: now, calendar: calendar,
                                            glucose: [], deliveries: [], meals: [], settings: Settings())
        XCTAssertNil(summary.timeInRange)
        XCTAssertNil(summary.meanMgdl)
        XCTAssertNil(summary.gmi)
        XCTAssertNil(summary.insulin)
        XCTAssertTrue(ForecastWindow.pastPoints([], now: now, unit: .mgdl).isEmpty)

        let goals = GoalProgress.make(period: .week, loopActive: false, now: now, calendar: calendar,
                                      glucose: [], meals: [], weights: [], settings: Settings())
        let glucoseGoal = goals.first { $0.kind == .timeInRange }
        XCTAssertNil(glucoseGoal?.average)
        XCTAssertEqual(glucoseGoal?.daysCounted, 0)
        XCTAssertEqual(glucoseGoal?.dayState, .unknown)
    }

    func testPeriodGoalCountsKnownDaysForXDaysOutOfN() {
        let dates = [0, 1, 2].map { calendar.date(byAdding: .day, value: -$0, to: now)! }
        let readings = dates.enumerated().map { index, date in
            GlucoseReading(date: date, mgdl: index == 1 ? 250 : 120, source: .libre)
        }
        let goal = GoalProgress.make(period: .week, loopActive: false, now: now, calendar: calendar,
                                     glucose: readings, meals: [], weights: [], settings: Settings())
            .first { $0.kind == .timeInRange }
        XCTAssertEqual(goal?.daysReached, 2)
        XCTAssertEqual(goal?.daysCounted, 3)
    }
}
