import XCTest
@testable import LoopV4Kit

/// Log : ce qui est vraiment parti (01/12/2026), et verrous nommés avec leurs valeurs.
final class LogDeliveryTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let now = Date(timeIntervalSince1970: 1_796_000_000)

    func testDoseRowsTagged() {
        let sent = InsulinLogEntry(id: "a", date: now, kind: .bolus, units: 5, declared: false, automatic: true)
        let declared = InsulinLogEntry(id: "b", date: now, kind: .bolus, units: 7, declared: true, automatic: false)
        let cut = InsulinLogEntry(id: "c", date: now, end: now.addingTimeInterval(1800), kind: .tempBasal, rate: 0,
                                  declared: false, automatic: true)
        let rows = InsulinLogRow.make(entries: [sent, declared, cut], actions: [], timeZone: paris)
        XCTAssertEqual(rows.first { $0.id.contains("a") }?.delivery, .injected)
        XCTAssertEqual(rows.first { $0.id.contains("b") }?.delivery, .declared)
        // Basale à 0 U/h : rien n'est injecté, elle est « appliquée » (04/12/2026).
        XCTAssertEqual(rows.first { $0.id == "dose-c" }?.delivery, .applied)
        XCTAssertEqual(InsulinLogRow.Delivery.applied.label, "✅ Appliqué")
    }

    func testActionsTagged() {
        XCTAssertEqual(InsulinLogRow.delivery(of: .bolusRefused), .notSent)
        XCTAssertEqual(InsulinLogRow.delivery(of: .bolusExpired), .notSent)
        XCTAssertEqual(InsulinLogRow.delivery(of: .bolusWithdrawn), .notSent)
        XCTAssertEqual(InsulinLogRow.delivery(of: .mealProposed), .notSent)
        XCTAssertEqual(InsulinLogRow.delivery(of: .mealHeld), .notSent)
        XCTAssertEqual(InsulinLogRow.origin(of: .mealHeld), "Loop")
        XCTAssertTrue(LoopAction(date: Date(), kind: .mealHeld, mode: .closed, simulated: false, units: 4, reason: "test").summary.contains("en attente de la fin du bolus"))
        XCTAssertEqual(InsulinLogRow.delivery(of: .bolusUncertain), .uncertain)
        // La validation n'a pas d'étiquette : la dose partie a sa propre ligne ✅.
        XCTAssertEqual(InsulinLogRow.delivery(of: .bolusValidated), .none)
        XCTAssertEqual(InsulinLogRow.Delivery.notSent.label, "❌ Pas envoyé")
        XCTAssertEqual(InsulinLogRow.Delivery.injected.label, "✅ Injecté")
    }

    /// (V104) Duo ou carré : jamais « ? U », « validée et faite » ni « proposée » pour une ligne qui dit autre chose.
    func testSplitLinesSayWhatHappened() {
        func row(_ kind: LoopAction.Kind, _ units: Double?) -> InsulinLogRow {
            InsulinLogRow.make(entries: [], actions: [LoopAction(date: now, kind: kind, mode: .closed, simulated: false, units: units,
                                                                 reason: LoopAction.splitPrefix + "essai")], timeZone: paris)[0]
        }
        for kind in [LoopAction.Kind.bolusValidated, .bolusWithdrawn, .bolusUncertain] {
            XCTAssertEqual(row(kind, nil).summary, "Bolus duo ou carré")
        }
        XCTAssertEqual(row(.bolusValidated, nil).delivery, .none)
        XCTAssertEqual(row(.bolusWithdrawn, nil).delivery, .notSent)
        XCTAssertEqual(row(.bolusUncertain, nil).delivery, .uncertain)
        XCTAssertEqual(row(.mealHeld, 4).summary, "Bolus duo ou carré : 4 U à valider")
        XCTAssertEqual(row(.mealHeld, 4).delivery, .notSent)
        XCTAssertEqual(row(.bolusRefused, 4).summary, "Bolus duo ou carré : 4 U annulées")
        let launched = row(.mealProposed, 4)
        XCTAssertEqual(launched.summary, "Bolus duo ou carré : 4 U")
        XCTAssertEqual(launched.delivery, .none, "ses envois ont leur propre ligne")
        XCTAssertEqual(launched.origin, "Validé")
    }

    private func input(iob: Double, low: Double) -> GhostInput {
        let past = stride(from: 60.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 150) }
        let future = stride(from: 5.0, through: 180, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: $0 == 90 ? low : 140)
        }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: iob,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0)
    }

    func testLocksDescribedWithValues() {
        let text = SafetyLocks.describe([.highIOB, .lowPrediction], input: input(iob: 9, low: 82), timeZone: paris)
        XCTAssertTrue(text.contains("insuline active 9 U (limite 8 U)"), text)
        XCTAssertTrue(text.contains("glycémie prévue 82 à"), text)
        XCTAssertTrue(text.contains("(seuil 90)"), text)
    }

    func testTechnicalLocksNeverOverridable() {
        XCTAssertFalse(SafetyLocks.overridableForMeals.contains(.pumpUncertain))
        XCTAssertFalse(SafetyLocks.overridableForMeals.contains(.night))
        XCTAssertTrue(SafetyLocks.overridableForMeals.contains(.highIOB))
    }

    func testOverriddenLocksDoNotWithdrawProposal() {
        var proposal = BolusProposal(date: now, kind: .enteredMeal, units: 4, glucose: 150, reason: "", mode: .closed,
                                     simulated: false)
        proposal.overriddenLocks = [.highIOB]
        let decision = GhostDecision(date: now.addingTimeInterval(60), correctionUnits: 0, mealUnits: 0, locks: [.highIOB],
                                     detectedMeal: nil, reason: "", realBolusUnits: 0, glucose: 150, insulinOnBoard: 9)
        if case .noLongerNeeded = BolusProposals.check(proposal, latest: decision, now: now.addingTimeInterval(60)) {
            XCTFail("Verrou accepté : la proposition doit rester")
        }
        let other = GhostDecision(date: now.addingTimeInterval(60), correctionUnits: 0, mealUnits: 0,
                                  locks: [.highIOB, .falling], detectedMeal: nil, reason: "", realBolusUnits: 0,
                                  glucose: 150, insulinOnBoard: 9)
        if case .give = BolusProposals.check(proposal, latest: other, now: now.addingTimeInterval(60)) {
            XCTFail("Nouveau verrou : la proposition doit être retirée")
        }
    }
}
