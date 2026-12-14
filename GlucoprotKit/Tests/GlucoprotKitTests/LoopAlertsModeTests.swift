import XCTest
@testable import GlucoprotKit

final class LoopAlertsModeTests: XCTestCase {
    private func defaults(_ mode: String?) -> UserDefaults {
        let d = UserDefaults(suiteName: "LoopAlertsModeTests." + UUID().uuidString)!
        if let mode { d.set(mode, forKey: LoopAlertsMute.modeKey) }
        return d
    }

    func testEssentialModeSilencesOnlyNonEssential() {
        let d = defaults("essential")
        for kind in [ForecastAlert.Kind.hypoNow, .hypo, .fastFall, .hyper, .pumpFailure] {
            XCTAssertFalse(LoopAlertsMute.silencedByMode(kind, defaults: d), "\(kind)")
        }
        for kind in [ForecastAlert.Kind.fastRise, .aboveExpected] {
            XCTAssertTrue(LoopAlertsMute.silencedByMode(kind, defaults: d), "\(kind)")
        }
    }

    func testAllOrUnreadableModeSilencesNothing() {
        for raw in [nil, "all", "bizarre"] {
            for kind in ForecastAlert.Kind.allCases {
                XCTAssertFalse(LoopAlertsMute.silencedByMode(kind, defaults: defaults(raw)))
            }
        }
    }
}
