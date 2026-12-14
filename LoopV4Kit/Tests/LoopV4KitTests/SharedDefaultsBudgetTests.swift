import XCTest
@testable import LoopV4Kit

final class SharedDefaultsBudgetTests: XCTestCase {
    func testOversizedKeyIsReported() {
        let suite = "budget-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("petit", forKey: "petite")
        defaults.set(Data(repeating: 7, count: 200_000), forKey: "grosse")
        let report = SharedDefaultsBudget.report(defaults)
        XCTAssertEqual(report.oversized.map(\.key), ["grosse"])
        XCTAssertGreaterThan(report.oversized[0].bytes, 200_000)
        XCTAssertGreaterThan(report.total, 200_000)
        XCTAssertEqual(SharedDefaultsBudget.totalLimit, 1_000_000)
        XCTAssertEqual(SharedDefaultsBudget.keyLimit, 100_000)
    }
}
