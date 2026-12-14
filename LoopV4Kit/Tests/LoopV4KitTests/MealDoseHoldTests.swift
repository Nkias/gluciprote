import XCTest
@testable import LoopV4Kit

final class MealDoseHoldTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var end: Date { t0.addingTimeInterval(7 * 60) }
    private var hold: MealDoseHold {
        MealDoseHold(id: "m1", carbs: 60, mealDate: t0, holdStart: t0, estimatedBolusEnd: end)
    }
    private func decide(_ now: Date, inProgress: Bool = false, manual: Bool = false, units: Double = 3,
                        locks: [SafetyLock] = []) -> MealDoseHoldDecision {
        MealDoseHoldPolicy.decide(hold: hold, now: now, bolusInProgress: inProgress, manualBolusSinceHold: manual,
                                  recalculatedUnits: units, otherLocks: locks)
    }

    func testWaitsWhileBolusInProgress() {
        XCTAssertEqual(decide(t0.addingTimeInterval(120), inProgress: true), .wait)
        XCTAssertEqual(MealDoseHoldPolicy.waitingText, "en attente de la fin du bolus")
    }

    func testProposesRecalculatedDoseWhenBolusEnded() {
        // 60 g / 10 = 6 U, correction 0,5 U, insuline active à jour 2,2 U : 4,3 U (pas de la pompe 0,05 U).
        let units = MealDoseHoldPolicy.recalculate(carbs: 60, carbRatio: 10, correction: 0.5, insulinOnBoard: 2.2)
        XCTAssertEqual(units, 4.3, accuracy: 0.001)
        XCTAssertEqual(decide(end.addingTimeInterval(30), units: units), .propose(units: units))
    }

    func testRecalculationBoundedAtZeroAndInvalidInputs() {
        XCTAssertEqual(MealDoseHoldPolicy.recalculate(carbs: 30, carbRatio: 10, correction: 0, insulinOnBoard: 5), 0)
        XCTAssertEqual(MealDoseHoldPolicy.recalculate(carbs: 30, carbRatio: 0, correction: 0, insulinOnBoard: 0), 0)
    }

    func testZeroRecalculatedDoseAbandons() {
        XCTAssertEqual(decide(end.addingTimeInterval(30), units: 0),
                       .abandon(reason: MealDoseHoldPolicy.zeroDoseAbandonText))
    }

    func testOtherLockMeansNothingSent() {
        XCTAssertEqual(decide(end.addingTimeInterval(30), locks: [.lowGlucose]), .wait)
    }

    func testExpirationBoundaries() {
        // Borne incluse : à exactement 10 min après la fin estimée, la dose est abandonnée.
        let expired = MealDoseHoldDecision.abandon(reason: MealDoseHoldPolicy.expiredAbandonText)
        XCTAssertEqual(decide(end.addingTimeInterval(9 * 60 + 59), inProgress: true), .wait)
        XCTAssertEqual(decide(end.addingTimeInterval(10 * 60), inProgress: true), expired)
        XCTAssertEqual(decide(end.addingTimeInterval(10 * 60 + 1), inProgress: true), expired)
    }

    func testManualBolusAbandonsWithExactText() {
        XCTAssertEqual(decide(t0.addingTimeInterval(120), inProgress: true, manual: true),
                       .abandon(reason: "Bolus fait dans Loop : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"))
    }

    func testManualBolusTakesPriorityAtExpirationAndOverReadyDose() {
        let manual = MealDoseHoldDecision.abandon(reason: MealDoseHoldPolicy.manualBolusAbandonText)
        XCTAssertEqual(decide(end.addingTimeInterval(10 * 60), inProgress: true, manual: true), manual)
        XCTAssertEqual(decide(end.addingTimeInterval(1), manual: true, units: 4), manual)
    }

    func testExpirationTakesPriorityOverReadyDoseAndOtherLock() {
        let expired = MealDoseHoldDecision.abandon(reason: MealDoseHoldPolicy.expiredAbandonText)
        XCTAssertEqual(decide(end.addingTimeInterval(10 * 60), units: 4), expired)
        XCTAssertEqual(decide(end.addingTimeInterval(10 * 60), locks: [.lowGlucose]), expired)
    }

    func testCodableRoundTrip() throws {
        let decoded = try JSONDecoder().decode(MealDoseHold.self, from: JSONEncoder().encode(hold))
        XCTAssertEqual(decoded, hold)
    }

    // MARK: - Glucides d'une proposition de repas (semi-fermée)

    private func meal(_ offset: TimeInterval, carbs: Double = 60) -> MealRecord {
        MealRecord(date: t0.addingTimeInterval(offset), carbs: carbs, moment: .dinner)
    }

    func testEnteredCarbsSingleEntryBeforeProposal() {
        let found = MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(-5 * 60)])
        XCTAssertEqual(found?.carbs, 60)
        XCTAssertEqual(found?.date, t0.addingTimeInterval(-5 * 60))
    }

    func testEnteredCarbsWindowBounds() {
        XCTAssertNotNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(-30 * 60)]))
        XCTAssertNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(-30 * 60 - 1)]))
        XCTAssertNotNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(60)]))
        XCTAssertNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(61)]))
    }

    func testEnteredCarbsAmbiguousOrInvalidGivesNil() {
        XCTAssertNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: []))
        XCTAssertNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(-60), meal(-120)]))
        XCTAssertNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(-60, carbs: 0)]))
        XCTAssertNil(MealDoseHoldPolicy.enteredCarbs(proposalDate: t0, meals: [meal(-60, carbs: .nan)]))
    }

    func testEnteredCarbsIgnoresMealsOutsideWindowWhenOneIsInside() {
        let found = MealDoseHoldPolicy.enteredCarbs(proposalDate: t0,
            meals: [meal(-30 * 60 - 1), meal(-30 * 60), meal(61)])
        XCTAssertEqual(found?.date, t0.addingTimeInterval(-30 * 60))
        XCTAssertEqual(found?.carbs, 60)
    }
    // MARK: - Dose indiquée par l'utilisateur : jamais recalculée ni réduite

    private var indicatedHold: MealDoseHold {
        MealDoseHold(id: "m1", carbs: 60, mealDate: t0, holdStart: t0, estimatedBolusEnd: end, unitsIndicated: true)
    }
    private func decideIndicated(_ now: Date, inProgress: Bool = false, manual: Bool = false, recalculated: Double = 1,
                                  indicated: Double? = 8) -> MealDoseHoldDecision {
        MealDoseHoldPolicy.decide(hold: indicatedHold, now: now, bolusInProgress: inProgress, manualBolusSinceHold: manual,
                                  recalculatedUnits: recalculated, indicatedUnits: indicated, otherLocks: [])
    }

    func testIndicatedDoseWaitsThenLeavesUnchangedWhateverTheInsulinOnBoard() {
        XCTAssertEqual(decideIndicated(t0.addingTimeInterval(120), inProgress: true), .wait)
        // Dose recalculée à 0 ou à 1 U (insuline active élevée) : la dose indiquée de 8 U repart entière.
        for recalculated in [0.0, 1.0, 8.0, 12.0] {
            XCTAssertEqual(decideIndicated(end.addingTimeInterval(30), recalculated: recalculated), .propose(units: 8))
        }
    }

    func testIndicatedDoseAbandonedOnlyOnManualBolusOrExpiration() {
        XCTAssertEqual(decideIndicated(end.addingTimeInterval(30), manual: true),
                       .abandon(reason: MealDoseHoldPolicy.manualBolusAbandonText))
        XCTAssertEqual(decideIndicated(MealDoseHoldPolicy.expiration(of: indicatedHold)),
                       .abandon(reason: MealDoseHoldPolicy.expiredAbandonText))
        XCTAssertEqual(decideIndicated(end.addingTimeInterval(30), recalculated: 0), .propose(units: 8))
    }

    func testIndicatedDoseInvalidValueAbandonsAndNeverFallsBackToRecalculation() {
        XCTAssertEqual(decideIndicated(end.addingTimeInterval(30), recalculated: 5, indicated: nil),
                       .abandon(reason: MealDoseHoldPolicy.invalidIndicatedAbandonText))
        XCTAssertEqual(decideIndicated(end.addingTimeInterval(30), recalculated: 5, indicated: 0),
                       .abandon(reason: MealDoseHoldPolicy.invalidIndicatedAbandonText))
    }

    func testNonIndicatedDoseKeepsRecalculationAndMinimum() {
        XCTAssertEqual(decide(end.addingTimeInterval(30), units: 2.5), .propose(units: 2.5))
        let confirmation = MealDoseHoldPolicy.confirm(hold: hold, decision: .propose(units: 2.5), readyUnits: 3, requestedUnits: 4)
        XCTAssertEqual(confirmation, .send(units: 2.5))
        XCTAssertEqual(MealDoseHoldPolicy.confirm(hold: hold, decision: .wait, readyUnits: 3, requestedUnits: 3),
                       .abandon(reason: MealDoseHoldPolicy.blockedAgainAbandonText))
        XCTAssertTrue(MealDoseHoldPolicy.abandonsWhenReadyLapses(hold))
    }

    func testIndicatedConfirmationSendsExactDoseAndNeverReduces() {
        XCTAssertEqual(MealDoseHoldPolicy.confirm(hold: indicatedHold, decision: .propose(units: 8), readyUnits: 8,
                                                  requestedUnits: 8), .send(units: 8))
        XCTAssertEqual(MealDoseHoldPolicy.confirm(hold: indicatedHold, decision: .wait, readyUnits: 8, requestedUnits: 8),
                       .backToWaiting)
        XCTAssertEqual(MealDoseHoldPolicy.confirm(hold: indicatedHold, decision: .propose(units: 8), readyUnits: 6,
                                                  requestedUnits: 8),
                       .abandon(reason: MealDoseHoldPolicy.changedIndicatedAbandonText))
        XCTAssertFalse(MealDoseHoldPolicy.abandonsWhenReadyLapses(indicatedHold))
    }

    func testIndicatedDoseAfterActiveBolusKeepsBoundaryValuesDespiteZeroRecalculation() {
        for units in [5.05, 25.0] {
            let duringBolus = MealDoseHoldPolicy.decide(hold: indicatedHold, now: t0.addingTimeInterval(60),
                bolusInProgress: true, manualBolusSinceHold: false, recalculatedUnits: 0,
                indicatedUnits: units, otherLocks: [])
            XCTAssertEqual(duringBolus, .wait)
            let afterBolus = MealDoseHoldPolicy.decide(hold: indicatedHold, now: end.addingTimeInterval(1),
                bolusInProgress: false, manualBolusSinceHold: false, recalculatedUnits: 0,
                indicatedUnits: units, otherLocks: [])
            XCTAssertEqual(afterBolus, .propose(units: units))
            XCTAssertEqual(MealDoseHoldPolicy.confirm(hold: indicatedHold, decision: afterBolus,
                readyUnits: units, requestedUnits: units), .send(units: units))
        }
    }

    func testOldHoldWithoutIndicatorDecodesAsNotIndicated() throws {
        let json = """
        {"id":"m1","carbs":60,"mealDate":0,"holdStart":0,"estimatedBolusEnd":0}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(MealDoseHold.self, from: json)
        XCTAssertFalse(decoded.unitsIndicated)
        let round = try JSONDecoder().decode(MealDoseHold.self, from: JSONEncoder().encode(indicatedHold))
        XCTAssertTrue(round.unitsIndicated)
        XCTAssertEqual(round, indicatedHold)
    }

    // MARK: - Données de Loop trop anciennes (14/12/2026)

    private var freshHold: MealDoseHold {
        MealDoseHold(id: "m2", carbs: 59, mealDate: t0, holdStart: t0, estimatedBolusEnd: t0, waitsForFreshData: true)
    }

    func testStaleDataRefusalIsRecognizedOnlyForDataTexts() {
        XCTAssertTrue(MealDoseHoldPolicy.isStaleDataRefusal(MealDoseHoldPolicy.staleDataText))
        XCTAssertTrue(MealDoseHoldPolicy.isStaleDataRefusal(MealDoseHoldPolicy.noLoopYetText))
        XCTAssertFalse(MealDoseHoldPolicy.isStaleDataRefusal("Verrous : glycémie 70 (seuil 80)."))
        XCTAssertFalse(MealDoseHoldPolicy.isStaleDataRefusal(nil))
    }

    func testStaleDataWaitsInsteadOfWithdrawing() {
        // Données de 11 min 30, repas saisi : attente, aucun retrait.
        XCTAssertEqual(MealDoseHoldPolicy.staleDataDecision(hold: freshHold, now: t0.addingTimeInterval(30)), .wait)
        XCTAssertEqual(MealDoseHoldPolicy.staleDataDecision(hold: freshHold, now: t0.addingTimeInterval(299)), .wait)
    }

    func testFreshDataSendsIndicatedDose() {
        var hold = freshHold
        hold.unitsIndicated = true
        let decision = MealDoseHoldPolicy.decide(hold: hold, now: t0.addingTimeInterval(40), bolusInProgress: false,
                                                 manualBolusSinceHold: false, recalculatedUnits: 0,
                                                 indicatedUnits: 12.6, otherLocks: [])
        XCTAssertEqual(decision, .propose(units: 12.6))
    }

    func testAbandonsAfterFiveMinutesWithRealReason() {
        let late = t0.addingTimeInterval(MealDoseHoldPolicy.freshDataLifetime)
        XCTAssertEqual(MealDoseHoldPolicy.staleDataDecision(hold: freshHold, now: late),
                       .abandon(reason: MealDoseHoldPolicy.freshDataExpiredText))
        XCTAssertTrue(MealDoseHoldPolicy.freshDataExpiredText.contains("trop anciennes"))
    }

    func testOtherLockDoesNotWaitWhenWaitingForFreshData() {
        // Autre verrou une fois les données fraîches : la dose est proposée, la revérification la refuse tout de suite.
        let decision = MealDoseHoldPolicy.decide(hold: freshHold, now: t0.addingTimeInterval(40), bolusInProgress: false,
                                                 manualBolusSinceHold: false, recalculatedUnits: 5,
                                                 otherLocks: [.lowGlucose])
        XCTAssertEqual(decision, .propose(units: 5))
        // Un hold de bolus garde son comportement : l'autre verrou attend.
        XCTAssertEqual(decide(end.addingTimeInterval(30), locks: [.lowGlucose]), .wait)
    }

    func testDecodingOldHoldWithoutFlag() throws {
        let data = try JSONEncoder().encode(hold)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "waitsForFreshData")
        let old = try JSONDecoder().decode(MealDoseHold.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(old.waitsForFreshData)
    }
}
