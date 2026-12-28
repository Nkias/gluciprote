import XCTest
@testable import LoopV4Kit

/// Mode « Toutes / Essentielles » (point 63) : chaque point d'envoi relevé est classé, la coupure ne change pas.
final class AlertsModeTests: XCTestCase {
    /// Identifiants réels relevés dans Loop et Gluciprote (14/12/2026), avec la classe attendue.
    private let inventory: [(String, Bool)] = [
        ("loopv4.hypoGuard", true), ("glucoprot.hypoNow", true), ("glucoprot.hypo", true), ("glucoprot.fastFall", true),
        ("glucoprot.island.low", true), ("glucoprot.alcohol.2026-12-14", true),
        ("glucoprot.hyper", true), ("glucoprot.island.high", true),
        ("loopv4.bolusProposal", true), ("loopv4.bolusProposal.rappel3", true), ("loopv4.bolusBlocked", true),
        ("loopv4.bolusSuggestion", true), ("loopv4.bolusAutomatic", true), ("loopv4.bolusCeiling", true),
        ("loopv4.autoMeal", true), ("loopv4.announcedMeal", true), ("loopv4.announcedMeal.snack", true),
        ("loopv4.announcedMeal.apero", true), ("loopv4.announcedMeal.sugar", true), ("loopv4.announcedMeal.carbs", true),
        ("loopv4.offMealRise", true), ("loopv4.tempBasalProposal", true), ("loopv4.tempBasalProposal.cancel", true),
        ("loopv4.tempBasalProposal.result", true), ("loopv4.basalCut.end", true), ("loopv4.basalCut.reminder.2", true),
        ("loopv4.pumpCheck.failure", true), ("loopv4.pumpCheck.clock", true), ("loopv4.pumpCheck.abc", true),
        ("gluciprote.prebolus.2026-12-14.lunch", true), ("gluciprote.prebolus.failed.X", true),
        ("glucoprot.unmatchedInsulin.X", true), ("glucoprot.mealFollowUp", true), ("bolusFailure", true),
        ("glucoprot.pumpFailure", true), ("loopv4.sensorGuard.open", true), ("loopv4.sensorGuard.warning", true),
        ("loopv4.sensorGuard.held", true), ("loopv4.pairing", true), ("glucoprot.loop.terminated", true),
        ("loopNotRunning3600.0", true), ("loopNotRunning7200.0", true), ("insulinActionRecovery", true),
        ("glucoprot.island.meal.lunch.2026-12-14", true),
        ("glucoprot.fastRise", false), ("glucoprot.aboveExpected", false), ("glucoprot.health.heartEvent", false),
        ("glucoprot.health.lowNightOxygen", false), ("glucoprot.health.restingHeartHigh", false),
        ("glucoprot.weight.2026-12-14", false), ("glucoprot.bilan.2026-12", false), ("glucoprot.basal.X", false),
        ("glucoprot.export.2027-01-10", true),
        ("suivi.prise-de-sang.rdv-1", false), ("loopv4.debrief", false), ("loopv4.action.UUID", false),
        ("loopv4.timing.UUID", false), ("loopv4.sensorGuard.resume", false), ("loopNotRunning1200.0", false),
        ("loopNotRunning2400.0", false), ("remoteBolus", false), ("remoteCarbs", false), ("missedMeal", false),
    ]

    func testEveryInventoriedIdentifierIsClassifiedAsExpected() {
        for (identifier, essential) in inventory {
            XCTAssertNotNil(AlertsCatalog.entry(for: identifier), "non classé : \(identifier)")
            XCTAssertEqual(AlertsCatalog.isEssential(identifier), essential, identifier)
        }
    }

    func testEveryKeptIdentifierOfTheMuteIsEssential() {
        for id in AlertsMuteStore.keptIdentifiers.union(AlertsMuteStore.keptLoopNotRunning) {
            XCTAssertTrue(AlertsCatalog.isEssential(id), id)
        }
    }

    func testUnknownIdentifierStaysEssential() {
        XCTAssertNil(AlertsCatalog.entry(for: "com.exemple.alerte-inconnue"))
        XCTAssertTrue(AlertsCatalog.isEssential("Medtrum.com.nightscout.medtrumkit.patch-fault"))
    }

    func testCatalogHasNoDuplicateIdentifier() {
        let ids = AlertsCatalog.entries.map(\.identifier)
        XCTAssertEqual(ids.count, Set(ids).count)
    }

    func testModeDefaultsToAllAndToleratesGarbage() {
        let defaults = UserDefaults(suiteName: "AlertsModeTests." + UUID().uuidString)!
        let store = AlertsModeStore(defaults: defaults)
        XCTAssertEqual(store.mode, .all)
        defaults.set("n'importe quoi", forKey: AlertsModeStore.key)
        XCTAssertEqual(store.mode, .all)
        store.mode = .essential
        XCTAssertEqual(AlertsModeStore(defaults: defaults).mode, .essential)
    }

    func testMuteScopeIsTheSameInBothModes() {
        let defaults = UserDefaults(suiteName: "AlertsModeTests." + UUID().uuidString)!
        let mute = AlertsMuteStore(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        mute.mute(.oneHour, now: now)
        for mode in AlertsMode.allCases {
            AlertsModeStore(defaults: defaults).mode = mode
            XCTAssertTrue(mute.shouldDeliver(identifier: "glucoprot.hypo", fireDate: nil, now: now))
            XCTAssertTrue(mute.shouldDeliver(identifier: "loopNotRunning3600.0", fireDate: nil, now: now))
            XCTAssertFalse(mute.shouldDeliver(identifier: "loopv4.bolusProposal", fireDate: nil, now: now))
            XCTAssertFalse(mute.shouldDeliver(identifier: "glucoprot.weight.x", fireDate: nil, now: now))
        }
    }
}
