import XCTest
@testable import GlucoprotKit

final class AlertSwitchesTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AlertSwitchesTests"
    override func setUp() { defaults = UserDefaults(suiteName: suite); defaults.removePersistentDomain(forName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testEverythingIsOnByDefaultWithTheOriginalThresholds() {
        XCTAssertTrue(AlertSwitch.allCases.allSatisfy { AlertSwitchStore.isOn($0, defaults: defaults) })
        XCTAssertEqual(AlertThresholds.hypo(defaults), 70)
        XCTAssertEqual(AlertThresholds.hyper(defaults), 250)
    }

    func testAnAlertCanBeTurnedOffExceptUnder55AndPumpFailure() {
        AlertSwitch.allCases.forEach { AlertSwitchStore.set(false, for: $0, defaults: defaults) }
        XCTAssertFalse(AlertSwitchStore.allows(.hyper, latestMgdl: 300, defaults: defaults))
        XCTAssertFalse(AlertSwitchStore.allows(.hypoNow, latestMgdl: 62, defaults: defaults))
        XCTAssertTrue(AlertSwitchStore.allows(.hypoNow, latestMgdl: 54, defaults: defaults))
        XCTAssertTrue(AlertSwitchStore.allows(.pumpFailure, latestMgdl: 300, defaults: defaults))
    }

    func testIslandLowAlwaysPassesUnder70() {
        AlertSwitchStore.set(false, for: .islandLow, defaults: defaults)
        XCTAssertFalse(AlertSwitchStore.allows(.low, mgdl: 78, defaults: defaults))
        XCTAssertTrue(AlertSwitchStore.allows(.low, mgdl: 69, defaults: defaults))
    }

    func testThresholdsOutOfRangeAreRefused() {
        AlertThresholds.setHypo(40, defaults: defaults); XCTAssertEqual(AlertThresholds.hypo(defaults), 70)
        AlertThresholds.setHyper(200, defaults: defaults); XCTAssertEqual(AlertThresholds.hyper(defaults), 200)
        defaults.set(9_000.0, forKey: AlertThresholds.hyperKey); XCTAssertEqual(AlertThresholds.hyper(defaults), 250)
    }

    /// Le calculateur de bolus garde 70, quel que soit le seuil de l'alerte.
    func testTheForecastFollowsTheAlertThresholdOnly() {
        let points = [0.0, 60].map { GlucoseForecast.Point(date: Date(timeIntervalSince1970: 1_800_000_000 + $0 * 60), value: $0 == 0 ? 100 : 78) }
        let settings = Settings()
        let kinds = { (hypo: Double) in
            GlucoseForecast.alerts(points: points, trend: nil, unexplained: 0, settings: settings, hypoMgdl: hypo, hyperLimit: 250).map(\.kind)
        }
        XCTAssertEqual(kinds(70), [])
        XCTAssertEqual(kinds(80), [.hypo])
        XCTAssertEqual(GlucoseUnit.mgdl.hypoThreshold, 70)
    }
}
