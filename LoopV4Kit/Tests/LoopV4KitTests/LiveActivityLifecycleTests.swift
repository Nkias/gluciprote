import XCTest
@testable import LoopV4Kit

final class LiveActivityLifecycleTests: XCTestCase {
    private func decide(_ phase: LiveActivityLifecycle.Phase, hours: Double = 0, foreground: Bool) -> LiveActivityLifecycle.Decision {
        LiveActivityLifecycle.decide(phase: phase, age: hours * 3600, foreground: foreground)
    }

    func testActiveActivityIsNeverEndedByForegroundReturn() {
        XCTAssertEqual(decide(.active, hours: 0.1, foreground: true), .update)
        XCTAssertEqual(decide(.active, hours: 1.5, foreground: true), .update)
        XCTAssertEqual(decide(.active, hours: 6.9, foreground: true), .update)
    }

    func testRenewalAtSevenHoursOnlyInForeground() {
        XCTAssertEqual(decide(.active, hours: 7, foreground: true), .recreate)
        XCTAssertEqual(decide(.active, hours: 7.5, foreground: false), .update)
    }

    func testDeadActivityRecreatedOnlyInForeground() {
        for phase in [LiveActivityLifecycle.Phase.ended, .dismissed, .absent] {
            XCTAssertEqual(decide(phase, foreground: true), .recreate)
            XCTAssertEqual(decide(phase, foreground: false), .keep)
        }
    }

    func testStaleRecreatedInForegroundUpdatedInBackground() {
        XCTAssertEqual(decide(.stale, hours: 1, foreground: true), .recreate)
        XCTAssertEqual(decide(.stale, hours: 1, foreground: false), .update)
        // Pas de recréation en rafale juste après une création.
        XCTAssertEqual(decide(.stale, hours: 0.05, foreground: true), .update)
    }
}
