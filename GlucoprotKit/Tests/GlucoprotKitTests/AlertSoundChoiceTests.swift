import XCTest
@testable import GlucoprotKit

/// Son par alerte, préalerte basse réglable et glycémie en cours de frappe (V102).
final class AlertSoundChoiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AlertSoundChoiceTests"
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }()

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func at(_ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: hour))!
    }

    private func silent(_ kind: ForecastAlert.Kind, _ hour: Int) -> Bool {
        AlertMonitor.isSilent(ForecastAlert(kind: kind, title: "t", message: "m"), settings: Settings(), readings: [],
                              now: at(hour), calendar: calendar, sounds: defaults)
    }

    func testEachAlertHasItsOwnChoice() {
        AlertSoundStore.set(.notAtNight, for: .hyper, defaults: defaults)
        AlertSoundStore.set(.silent, for: .afterMeal, defaults: defaults)
        XCTAssertTrue(silent(.hyper, 3))
        XCTAssertFalse(silent(.hyper, 6))
        XCTAssertTrue(silent(.aboveExpected, 14))
        XCTAssertFalse(silent(.fastRise, 3))
    }

    func testCriticalAlertsNeverFollowTheseChoices() {
        for group in AlertSoundGroup.allCases { AlertSoundStore.set(.silent, for: group, defaults: defaults) }
        for kind in [ForecastAlert.Kind.hypoNow, .hypo, .pumpFailure] {
            XCTAssertFalse(silent(kind, 3), kind.rawValue)
        }
    }

    func testIslandPrealertAlwaysSoundsUnderHypoThreshold() {
        AlertSoundStore.set(.silent, for: .lowPrealert, defaults: defaults)
        func island(_ mgdl: Double) -> Bool {
            AlertSoundStore.islandIsSilent(.low, mgdl: mgdl, hyperAlarms: true, now: at(3), calendar: calendar, defaults: defaults)
        }
        XCTAssertTrue(island(78))
        XCTAssertFalse(island(69))
    }

    func testFastFallCanBeSilentAtNightButNeverUnder55() {
        AlertSoundStore.set(.notAtNight, for: .fastFall, defaults: defaults)
        func silent(_ mgdl: Double, hour: Int) -> Bool {
            AlertMonitor.isSilent(ForecastAlert(kind: .fastFall, title: "t", message: "m"), settings: Settings(),
                                  readings: [GlucoseReading(date: at(hour), mgdl: mgdl, source: .libre)],
                                  now: at(hour), calendar: calendar, sounds: defaults)
        }
        XCTAssertTrue(silent(90, hour: 3))
        XCTAssertFalse(silent(90, hour: 14))
        XCTAssertFalse(silent(50, hour: 3))
    }

    func testUnknownValueKeepsSound() {
        defaults.set("n'importe quoi", forKey: AlertSoundStore.key(.hyper))
        XCTAssertEqual(AlertSoundStore.choice(.hyper, hyperAlarms: true, defaults: defaults), .always)
        XCTAssertEqual(AlertSoundStore.choice(.lowPrealert, hyperAlarms: false, defaults: defaults), .always)
    }

    func testPrealertThresholdRefusesOtherValues() {
        LowPrealertThreshold.set(40, defaults: defaults)
        XCTAssertEqual(LowPrealertThreshold.current(defaults), 80)
        LowPrealertThreshold.set(85, defaults: defaults)
        XCTAssertEqual(LowPrealertThreshold.current(defaults), 85)
    }

    func testTypingChangesNothingBeforeValidation() {
        var entry = GlucoseEntryDraft()
        let confirmed: Double? = 140
        entry.type(1, confirmed: confirmed)
        entry.type(12, confirmed: confirmed)
        entry.type(120, confirmed: confirmed)
        XCTAssertTrue(entry.isPending)
        XCTAssertEqual(entry.displayed(confirmed: confirmed), 120)
        XCTAssertEqual(entry.take(), 120)
        XCTAssertFalse(entry.isPending)
    }

    func testClosingKeyboardIsNotTyping() {
        var entry = GlucoseEntryDraft()
        entry.type(140, confirmed: 140)
        XCTAssertFalse(entry.isPending)
        entry.type(nil, confirmed: 140)
        XCTAssertTrue(entry.isCleared)
        entry.cancel()
        XCTAssertEqual(entry.displayed(confirmed: 140), 140)
    }
}
