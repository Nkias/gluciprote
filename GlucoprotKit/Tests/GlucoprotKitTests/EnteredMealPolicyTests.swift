import XCTest
@testable import GlucoprotKit

final class EnteredMealPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func decision(_ outcome: EnteredMealPolicy.NoDoseOutcome) -> EnteredMealPolicy.CarbsDecision {
        EnteredMealPolicy.carbsDecision(for: outcome, now: now)
    }

    func testRefusedSendsCarbsNow() { XCTAssertEqual(decision(.refused), .sendCarbsNow) }
    func testCancelledSendsCarbsNow() { XCTAssertEqual(decision(.cancelled), .sendCarbsNow) }
    func testLoopModeChangedSendsCarbsNow() { XCTAssertEqual(decision(.loopModeChanged), .sendCarbsNow) }
    func testExpiredSendsCarbsNow() { XCTAssertEqual(decision(.expired), .sendCarbsNow) }
    func testSecondMealNoSendsCarbsNow() { XCTAssertEqual(decision(.secondMealNo), .sendCarbsNow) }
    func testSecondMealTimeoutSendsCarbsNow() { XCTAssertEqual(decision(.secondMealTimeout), .sendCarbsNow) }

    func testSecondMealAskedWaitsFiveMinutes() {
        XCTAssertEqual(decision(.secondMealAsked), .waitForAnswer(deadline: now.addingTimeInterval(300)))
        XCTAssertEqual(EnteredMealPolicy.secondMealAnswerTimeout, 300)
    }

    func testTimeoutBounds() {
        let deadline = now.addingTimeInterval(EnteredMealPolicy.secondMealAnswerTimeout)
        XCTAssertFalse(EnteredMealPolicy.isSecondMealTimedOut(deadline: deadline, now: now.addingTimeInterval(299)))
        XCTAssertTrue(EnteredMealPolicy.isSecondMealTimedOut(deadline: deadline, now: now.addingTimeInterval(300)))
        XCTAssertTrue(EnteredMealPolicy.isSecondMealTimedOut(deadline: deadline, now: now.addingTimeInterval(301)))
    }

    func testTexts() {
        XCTAssertEqual(EnteredMealPolicy.noInsulinCarbsInLoopText, "Aucune insuline envoyée ; glucides enregistrés dans Loop")
        XCTAssertEqual(EnteredMealPolicy.notSentToLoopText, "dose annulée, glucides envoyés à Loop")
    }

    func testHeldWaitingTextIsRecognised() {
        let text = "en attente de la fin du bolus de 5 U, fin estimée vers 14:07"
        XCTAssertTrue(EnteredMealPolicy.isHeldWaiting(text))
        XCTAssertFalse(EnteredMealPolicy.isHeldWaiting("Demande transmise à Loop : la notification confirme le résultat de la pompe."))
        XCTAssertFalse(EnteredMealPolicy.isHeldWaiting("Aucune insuline envoyée : verrous"))
    }

    // Dose indiquée par l'utilisateur : l'indicateur suit la saisie, et survit à une relance.
    func testTypedDoseIsIndicatedButCalculatedDoseIsNot() {
        XCTAssertTrue(EnteredMealPolicy.isUnitsIndicated(typedDose: 8))
        XCTAssertFalse(EnteredMealPolicy.isUnitsIndicated(typedDose: nil))
        XCTAssertFalse(EnteredMealPolicy.isUnitsIndicated(typedDose: 0))
        XCTAssertFalse(EnteredMealPolicy.isUnitsIndicated(typedDose: .nan))
    }

    func testPendingAndHeldKeepIndicatorAndDecodeOldDataAsNotIndicated() throws {
        let id = UUID()
        let pending = EnteredMealDelivery.Pending(mealID: id, units: 8, carbs: 60, foodType: "x", mealDate: now,
                                                  startedAt: now, unitsIndicated: true)
        XCTAssertEqual(try JSONDecoder().decode(EnteredMealDelivery.Pending.self, from: JSONEncoder().encode(pending)), pending)
        let held = EnteredMealDelivery.Held(mealID: id, foodType: "x", since: now, unitsIndicated: true)
        XCTAssertEqual(try JSONDecoder().decode(EnteredMealDelivery.Held.self, from: JSONEncoder().encode(held)), held)
        let oldPending = Data("{\"mealID\":\"\(id.uuidString)\",\"units\":3,\"carbs\":30,\"foodType\":\"x\",\"mealDate\":0,\"startedAt\":0}".utf8)
        XCTAssertFalse(try JSONDecoder().decode(EnteredMealDelivery.Pending.self, from: oldPending).unitsIndicated)
        let oldHeld = Data("{\"mealID\":\"\(id.uuidString)\",\"foodType\":\"x\",\"since\":0}".utf8)
        XCTAssertFalse(try JSONDecoder().decode(EnteredMealDelivery.Held.self, from: oldHeld).unitsIndicated)
    }
}
