import XCTest
@testable import LoopV4Kit

/// Filtre « Toutes / Essentielles » (L9-T2) : lu par `AlertsMuteStore.shouldDeliver`, point de passage unique du filtre de Loop.
final class AlertsModeFilterTests: XCTestCase {
    private func make(_ mode: String?) -> (AlertsMuteStore, UserDefaults) {
        let d = UserDefaults(suiteName: "AlertsModeFilterTests." + UUID().uuidString)!
        if let mode { d.set(mode, forKey: AlertsModeStore.key) }
        return (AlertsMuteStore(defaults: d), d)
    }

    func testEssentialModeKeepsEssentialAlert() {
        let (s, _) = make("essential")
        XCTAssertTrue(s.shouldDeliver(identifier: "glucoprot.hypoNow", fireDate: nil))
        XCTAssertTrue(s.shouldDeliver(identifier: "bolusFailure", fireDate: nil))
        XCTAssertTrue(s.shouldDeliver(identifier: "identifiant.inconnu", fireDate: nil))
    }

    func testEssentialModeSilencesNonEssential() {
        let (s, _) = make("essential")
        XCTAssertFalse(s.shouldDeliver(identifier: "glucoprot.fastRise", fireDate: nil))
        XCTAssertFalse(s.shouldDeliver(identifier: "glucoprot.weight.lundi", fireDate: nil))
    }

    func testAllModeDeliversNonEssential() {
        let (s, _) = make("all")
        XCTAssertTrue(s.shouldDeliver(identifier: "glucoprot.fastRise", fireDate: nil))
    }

    func testUnknownOrUnreadableModeIsAll() {
        for raw in [nil, "n'importe quoi", ""] {
            let (s, _) = make(raw)
            XCTAssertTrue(s.shouldDeliver(identifier: "glucoprot.fastRise", fireDate: nil), "mode \(raw ?? "absent")")
        }
        let (s, d) = make(nil)
        d.set(42, forKey: AlertsModeStore.key)
        XCTAssertTrue(s.shouldDeliver(identifier: "glucoprot.fastRise", fireDate: nil))
    }

    func testMuteStillAppliesInEssentialMode() {
        let (s, _) = make("essential")
        s.mute(.fourHours)
        XCTAssertTrue(s.shouldDeliver(identifier: "glucoprot.hypoNow", fireDate: nil))
        XCTAssertFalse(s.shouldDeliver(identifier: "loopv4.bolusBlocked", fireDate: nil))
        XCTAssertFalse(s.shouldDeliver(identifier: "glucoprot.fastRise", fireDate: nil))
    }
}

/// Garde-fou : ce qui touche à la glycémie basse, à la pompe, au capteur et aux doses reste essentiel.
final class AlertsEssentialSafetyTests: XCTestCase {
    func testSafetyAlertsAreAlwaysEssential() {
        let ids = ["loopv4.hypoGuard", "glucoprot.hypoNow", "glucoprot.hypo", "glucoprot.fastFall", "glucoprot.island.low",
                   "glucoprot.pumpFailure", "loopv4.sensorGuard.open", "loopv4.sensorGuard.warning", "loopv4.sensorGuard.held",
                   "loopv4.pairing", "loopv4.bolusBlocked", "loopv4.bolusProposal.1", "loopv4.bolusSuggestion",
                   "loopv4.bolusAutomatic", "loopv4.bolusCeiling", "loopv4.pumpCheck.abc", "loopv4.tempBasalProposal.x",
                   "loopv4.basalCut.x", "bolusFailure", "insulinActionRecovery", "loopNotRunning3600.0", "loopNotRunning7200.0"]
        for id in ids { XCTAssertTrue(AlertsCatalog.isEssential(id), id) }
    }

    func testNoEssentialPrefixIsShadowedByNonEssentialEntry() {
        for entry in AlertsCatalog.entries where entry.essential {
            XCTAssertTrue(AlertsCatalog.isEssential(entry.identifier), entry.identifier)
        }
    }
}
