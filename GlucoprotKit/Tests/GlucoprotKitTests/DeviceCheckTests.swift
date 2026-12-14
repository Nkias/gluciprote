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
