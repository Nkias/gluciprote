import XCTest
@testable import GlucoprotKit

final class AlertsModeSettingTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "AlertsModeSettingTests")!
        d.removePersistentDomain(forName: "AlertsModeSettingTests")
        return d
    }

    func testAbsentOuIllisibleDonneToutes() {
        let d = defaults()
        XCTAssertEqual(AlertsModeSetting.current(d), "all")
        d.set("n'importe quoi", forKey: AlertsModeSetting.key)
        XCTAssertEqual(AlertsModeSetting.current(d), "all")
    }

    func testEcritureEtRelecture() {
        let d = defaults()
        AlertsModeSetting.set("essential", defaults: d)
        XCTAssertEqual(AlertsModeSetting.current(d), "essential")
        AlertsModeSetting.set("bidon", defaults: d)
        XCTAssertEqual(AlertsModeSetting.current(d), "essential")
    }

    func testResume() {
        XCTAssertEqual(AlertsModeSetting.summary(mode: "essential", muteStatus: "Coupées jusqu'à 7 h"), "Essentielles · coupées jusqu'à 7 h")
        XCTAssertEqual(AlertsModeSetting.summary(mode: "all", muteStatus: nil), "Toutes")
    }
}
