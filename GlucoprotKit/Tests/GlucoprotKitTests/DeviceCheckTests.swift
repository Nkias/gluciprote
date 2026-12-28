import XCTest
@testable import GlucoprotKit

final class DeviceCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var healthy: LoopDeviceSnapshot {
        LoopDeviceSnapshot(lastLoopCompleted: now.addingTimeInterval(-120), reservoirUnits: 120,
                           pumpExpiry: now.addingTimeInterval(40 * 3600), sensorExpiry: now.addingTimeInterval(5 * 86400),
                           pumpLifecyclePercent: 0.4, sensorLifecyclePercent: 0.3)
    }

    func testNothingToReport() {
        XCTAssertEqual(DeviceCheck.issues(snapshot: healthy, now: now), [])
    }

    func testAbsentDataRaisesNothing() {
        XCTAssertEqual(DeviceCheck.issues(snapshot: LoopDeviceSnapshot(), now: now), [])
    }

    func testLoopStaleAlone() {
        var s = healthy; s.lastLoopCompleted = now.addingTimeInterval(-DeviceCheck.loopStaleAfter - 1)
        XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), [.loopStale])
    }

    func testReservoirLowAlone() {
        var s = healthy; s.reservoirUnits = DeviceCheck.reservoirLowUnits - 1
        XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), [.reservoirLow])
    }

    func testPumpExpiryAlone() {
        var s = healthy; s.pumpExpiry = now.addingTimeInterval(DeviceCheck.expiryWarning - 60)
        XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), [.pumpExpiring])
    }

    func testSensorExpiryAlone() {
        var s = healthy; s.sensorExpiry = now.addingTimeInterval(-60)
        XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), [.sensorExpiring])
    }

    func testLifecyclePercentAlone() {
        var s = healthy; s.pumpLifecyclePercent = 0.95
        XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), [.pumpExpiring])
        s = healthy; s.sensorLifecyclePercent = 0.95
        XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), [.sensorExpiring])
    }
}

extension DeviceCheckTests {
    private func patch(_ remaining: TimeInterval = 74280, age: TimeInterval = 60,
                       state: UInt8 = 32, start: TimeInterval = -172800) -> [String: Any] {
        ["isOnboarded": true, "pumpState": state, "lastSync": now.addingTimeInterval(-age),
         "patchActivatedAt": now.addingTimeInterval(start),
         "patchGracePeriodFrom": now.addingTimeInterval(remaining),
         "patchExpiresAt": now.addingTimeInterval(remaining + 28800)]
    }

    func testPatchUsesSameDeadlineAsLoop() {
        let value = PatchDisplay(state: patch())
        XCTAssertEqual(value?.text(at: now), "20 h 38 restantes")
        XCTAssertEqual(value?.text(at: now.addingTimeInterval(60)), "20 h 37 restantes")
        XCTAssertEqual(PatchDisplay(state: patch(59))?.text(at: now), "moins d’une minute")
        XCTAssertEqual(PatchDisplay(state: patch(3600))?.text(at: now), "1 h 00 restante")
    }

    func testSuspendedPatchShowsDeadlineAndStatusOnlyWhileFresh() {
        for code: UInt8 in 64...70 {
            let item = PatchDisplay(state: patch(3600, state: code))
            XCTAssertEqual(item?.text(at: now), "pompe suspendue, 1 h 00 restante")
            XCTAssertEqual(PatchDisplay(state: patch(0, state: code))?.text(at: now), "pompe suspendue, délai de grâce")
            XCTAssertNil(PatchDisplay(state: patch(-28800, state: code))?.text(at: now))
            XCTAssertNil(PatchDisplay(state: patch(age: DeviceCheck.loopStaleAfter + 1, state: code))?.text(at: now))
        }
        for code: UInt8 in [63, 71, 100, 101, 102, 103] {
            XCTAssertNil(PatchDisplay(state: patch(state: code)))
        }
    }

    func testPatchRejectsIncompleteIncoherentOrInactiveState() {
        let fields = patch()
        for key in fields.keys {
            XCTAssertNil(PatchDisplay(state: fields.filter { $0.key != key }), key)
        }
        XCTAssertNil(PatchDisplay(state: patch(3600, start: 60)))
        XCTAssertNil(PatchDisplay(state: patch(3600, start: -30)))
        for code: UInt8 in [0, 1, 96, 97, 98, 99, 128, 255] {
            XCTAssertNil(PatchDisplay(state: patch(state: code)))
        }
        var invalid = fields
        invalid["patchExpiresAt"] = now
        XCTAssertNil(PatchDisplay(state: invalid))
        invalid = fields
        invalid["patchGracePeriodFrom"] = Date(timeIntervalSinceReferenceDate: .nan)
        XCTAssertNil(PatchDisplay(state: invalid))
    }

    func testPatchMissingStaleAndFutureSync() {
        XCTAssertNil(PatchDisplay(state: [:]))
        XCTAssertNil(PatchDisplay(state: patch(age: -1))?.text(at: now))
        XCTAssertNil(PatchDisplay(state: patch(age: DeviceCheck.loopStaleAfter + 1))?.text(at: now))
        let value = PatchDisplay(state: patch(age: 0))
        XCTAssertNil(value?.text(at: now.addingTimeInterval(DeviceCheck.loopStaleAfter + 1)))
    }

    func testPatchGraceAndExpiredDoNotPromiseTime() {
        XCTAssertEqual(PatchDisplay(state: patch(0))?.text(at: now), "délai de grâce")
        XCTAssertEqual(PatchDisplay(state: patch(-60))?.text(at: now), "délai de grâce")
        XCTAssertNil(PatchDisplay(state: patch(-28800))?.text(at: now))
    }

    func testPatchRenewalAndMidnight() {
        let old = PatchDisplay(state: patch(3600))
        let renewed = PatchDisplay(state: patch(259140, age: 0, state: 33, start: -60))
        XCTAssertNotEqual(old, renewed)
        XCTAssertEqual(renewed?.text(at: now), "71 h 59 restantes")
        let midnight = Date(timeIntervalSince1970: 1800057600)
        let fields = patch(300).mapValues { value -> Any in
            guard let date = value as? Date else { return value }
            return date.addingTimeInterval(midnight.timeIntervalSince(now) - 60)
        }
        XCTAssertEqual(PatchDisplay(state: fields)?.text(at: midnight), "4 min restantes")
    }

    func testPatchDisplayLeavesWarningsIntact() {
        for pct in [0.2, 0.95, 1.0, 100.0] {
            var s = healthy
            s.pumpLifecyclePercent = pct
            let warnings = DeviceCheck.issues(snapshot: s, now: now)
            s.patchDisplay = PatchDisplay(state: patch())
            XCTAssertEqual(DeviceCheck.issues(snapshot: s, now: now), warnings)
            XCTAssertEqual(s.patchDisplay?.text(at: now), "20 h 38 restantes")
        }
    }
}
