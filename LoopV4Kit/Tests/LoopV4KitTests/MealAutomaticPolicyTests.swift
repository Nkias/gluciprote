import XCTest
@testable import LoopV4Kit

final class MealAutomaticPolicyTests: XCTestCase {
    private let zone = TimeZone(secondsFromGMT: 0)!
    private let noon = Date(timeIntervalSince1970: 12 * 3600)

    func testClosedSendsAndOtherModesKeepValidation() {
        XCTAssertTrue(MealAutomaticPolicy.sendsAutomatically(mode: .closed))
        XCTAssertFalse(MealAutomaticPolicy.sendsAutomatically(mode: .semiClosed))
        XCTAssertFalse(MealAutomaticPolicy.sendsAutomatically(mode: .open))
        XCTAssertNil(MealAutomaticPolicy.refusal(mode: .closed, units: 4, insulinOnBoard: 10, now: noon, timeZone: zone))
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .semiClosed, units: 4, insulinOnBoard: 10, now: noon, timeZone: zone))
    }

    func testNightAndPerSendMaximumRemainBlocked() {
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .closed, units: 4, insulinOnBoard: 0,
                                                   now: Date(timeIntervalSince1970: 2 * 3600), timeZone: zone))
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .closed, units: 5.05, insulinOnBoard: 0, now: noon, timeZone: zone))
        XCTAssertEqual(MealAutomaticPolicy.nextPart(12), 5)
        XCTAssertEqual(MealAutomaticPolicy.nextPart(2.5), 2.5)
        XCTAssertEqual(MealAutomaticPolicy.nextPart(.nan), 0)
    }

    func testMealIOBLimitEighteenAndClearCard() {
        XCTAssertEqual(AutoMealDosing.mealInsulinOnBoardLimit, 18)
        let reason = MealAutomaticPolicy.refusal(mode: .closed, units: 4, insulinOnBoard: 18.5, now: noon, timeZone: zone)
        XCTAssertEqual(reason.map(MealAutomaticPolicy.refusalText), "Aucune insuline envoyée : l'insuline active dépasse 18 U")
        XCTAssertNil(MealAutomaticPolicy.refusal(mode: .closed, units: 4, insulinOnBoard: 18, now: noon, timeZone: zone))
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .closed, units: 4, insulinOnBoard: .nan, now: noon, timeZone: zone))
    }

    func testSecondMealWithinThirtyMinutesIsRefused() {
        XCTAssertTrue(MealAutomaticPolicy.isSecondMeal(lastMeal: noon, now: noon.addingTimeInterval(29 * 60)))
        XCTAssertTrue(MealAutomaticPolicy.isSecondMeal(lastMeal: noon, now: noon))
        XCTAssertFalse(MealAutomaticPolicy.isSecondMeal(lastMeal: noon, now: noon.addingTimeInterval(30 * 60)))
        XCTAssertFalse(MealAutomaticPolicy.isSecondMeal(lastMeal: nil, now: noon))
        XCTAssertTrue(MealAutomaticPolicy.isSecondMeal(lastMeal: noon.addingTimeInterval(3600), now: noon))
    }

    func testCeilingRequiresFaceIDWithoutChangingCeiling() {
        XCTAssertEqual(BolusCeiling.limit, 25)
        XCTAssertTrue(BolusCeiling.exceeds(recent: 25, units: 1))
        XCTAssertEqual(MealAutomaticPolicy.refusalText("25 U de bolus en 3 h"),
                       "Plafond de 25 U sur 3 h atteint : valide la dose avec Face ID")
    }

    func testIndicatedDoseSingleSendBoundsAndUsualDoseStillSplits() {
        for units in [5.05, 25.0] {
            XCTAssertEqual(MealAutomaticPolicy.nextPart(units, indicated: true), units, accuracy: 0.0001)
            XCTAssertNil(MealAutomaticPolicy.remainder(total: units, part: units, indicated: true))
            XCTAssertFalse(MealAutomaticPolicy.exceedsSingleSend(units: units, indicated: true))
            XCTAssertNil(MealAutomaticPolicy.refusal(mode: .closed, units: units, insulinOnBoard: 0,
                                                   now: noon, timeZone: zone, indicated: true))
        }
        XCTAssertTrue(MealAutomaticPolicy.exceedsSingleSend(units: 25.05, indicated: true))
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .closed, units: 25.05, insulinOnBoard: 0,
                                                   now: noon, timeZone: zone, indicated: true))
        XCTAssertEqual(MealAutomaticPolicy.nextPart(5.05), 5)
        XCTAssertEqual(MealAutomaticPolicy.remainder(total: 5.05, part: 5, indicated: false), 0.05)
    }

    private func episode() -> AutoMealEpisode {
        AutoMealEpisode(moment: .lunch, mealTime: noon, start: noon, estimatedUnits: 20, baselineGlucose: 150)
    }

    func testFourHourMealWithThreeEntriesKeepsSameEpisode() throws {
        var e = episode()
        let identity = e.id
        e.sentUnits = 4
        e.deliveredUnits = 3
        for minutes in [0.0, 90, 180] {
            let date = noon.addingTimeInterval(minutes * 60)
            e = try XCTUnwrap(AutoMealDosing.incorporating(e, totalUnits: 24, mealDate: date, carbEntryID: UUID(), now: date, maxBolus: 30))
            // La montée de chaque plat permet de continuer jusqu'à la saisie suivante.
            e.riseSeen = true
            let later = date.addingTimeInterval(89 * 60)
            XCTAssertEqual(AutoMealDosing.next(e, glucose: [GlucosePoint(date: later, mgdl: 180)], now: later, timeZone: zone), .send(5))
        }
        XCTAssertEqual(e.id, identity)
        XCTAssertEqual(e.sentUnits, 4)
        XCTAssertEqual(e.deliveredUnits, 3)
        XCTAssertEqual(e.remainingUnits, 20)
        XCTAssertEqual(e.enteredCarbIDs?.count, 3)
        let fourHours = noon.addingTimeInterval(4 * 3600)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: [GlucosePoint(date: fourHours, mgdl: 180)], now: fourHours, timeZone: zone), .send(5))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: [], now: noon.addingTimeInterval(5 * 3600), timeZone: zone), .end(.windowOver))
    }

    func testNoNewEntryEndsAtTwoHoursAndNoRiseTimerRestarts() throws {
        var plain = episode()
        plain.riseSeen = true
        XCTAssertEqual(AutoMealDosing.next(plain, glucose: [], now: noon.addingTimeInterval(2 * 3600), timeZone: zone), .end(.windowOver))
        let date = noon.addingTimeInterval(90 * 60)
        let e = try XCTUnwrap(AutoMealDosing.incorporating(plain, totalUnits: 24, mealDate: date, carbEntryID: UUID(), now: date, maxBolus: 30))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: [], now: date.addingTimeInterval(59 * 60), timeZone: zone), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: [], now: date.addingTimeInterval(60 * 60), timeZone: zone), .end(.noRise))
    }

    func testDeliveredTotalIsSumOfConfirmedPartsOnly() {
        var e = episode()
        for units in [2.0, 5, 1.5] { e = AutoMealDosing.confirmingDelivery(e, units: units) }
        XCTAssertEqual(e.deliveredUnits, 8.5)
        XCTAssertEqual(AutoMealDosing.confirmingDelivery(e, units: .nan), e)
        e.deliveredUnits = nil
        XCTAssertNil(AutoMealDosing.confirmingDelivery(e, units: 2).deliveredUnits)
    }

    func testSameCarbEntryCannotBeCountedTwiceAndOldFilesDecode() throws {
        let id = UUID()
        let e = try XCTUnwrap(AutoMealDosing.incorporating(episode(), totalUnits: 12, mealDate: noon, carbEntryID: id, now: noon, maxBolus: 30))
        XCTAssertNil(AutoMealDosing.incorporating(e, totalUnits: 24, mealDate: noon, carbEntryID: id, now: noon, maxBolus: 30))
        XCTAssertEqual(e.enteredCarbIDs, [id])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as? [String: Any])
        for key in ["lastEntryAt", "enteredMealDates", "enteredCarbIDs", "deliveredUnits"] { json.removeValue(forKey: key) }
        let old = try JSONDecoder().decode(AutoMealEpisode.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.lastEntryAt)
        XCTAssertNil(old.deliveredUnits)
    }

    func testIndicatedDoseOf8UnitsIsOneSingleSendWithoutRemainder() {
        XCTAssertEqual(MealAutomaticPolicy.nextPart(8, indicated: true), 8)
        XCTAssertNil(MealAutomaticPolicy.remainder(total: 8, part: MealAutomaticPolicy.nextPart(8, indicated: true), indicated: true))
        XCTAssertNil(MealAutomaticPolicy.refusal(mode: .closed, units: 8, insulinOnBoard: 0, now: Date(timeIntervalSince1970: 1_800_000_000 + 12 * 3600),
                                                 timeZone: TimeZone(identifier: "UTC")!, indicated: true))
    }

    func testNonIndicatedDoseIsStillSplitAtFiveUnits() {
        XCTAssertEqual(MealAutomaticPolicy.nextPart(8), 5)
        XCTAssertEqual(MealAutomaticPolicy.remainder(total: 8, part: 5, indicated: false), 3)
        XCTAssertTrue(MealAutomaticPolicy.exceedsSingleSend(units: 8, indicated: false))
        XCTAssertFalse(MealAutomaticPolicy.exceedsSingleSend(units: 8, indicated: true))
    }

    func testIndicatedDoseAboveCeilingIsRefusedWholeNeverReduced() {
        XCTAssertTrue(MealAutomaticPolicy.exceedsSingleSend(units: 26, indicated: true))
        let noon = Date(timeIntervalSince1970: 1_800_000_000 + 12 * 3600)
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .closed, units: 26, insulinOnBoard: 0, now: noon,
                                                    timeZone: TimeZone(identifier: "UTC")!, indicated: true))
    }
}
