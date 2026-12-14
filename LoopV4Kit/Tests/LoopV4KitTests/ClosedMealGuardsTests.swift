import XCTest
@testable import LoopV4Kit

final class ClosedMealGuardsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testAdmissionRefusesOldRequest() {
        XCTAssertNil(EnteredMealAdmission.refusal(mealDate: t0, now: t0.addingTimeInterval(25), bolusSinceMeal: 0, lastSend: nil))
        XCTAssertNotNil(EnteredMealAdmission.refusal(mealDate: t0, now: t0.addingTimeInterval(91), bolusSinceMeal: 0, lastSend: nil))
        XCTAssertNotNil(EnteredMealAdmission.refusal(mealDate: t0.addingTimeInterval(300), now: t0, bolusSinceMeal: 0, lastSend: nil))
    }

    func testAdmissionRefusesAnyBolusOrUnreadableOrAutoSendSinceMeal() {
        let now = t0.addingTimeInterval(25)
        XCTAssertNotNil(EnteredMealAdmission.refusal(mealDate: t0, now: now, bolusSinceMeal: 0.05, lastSend: nil))
        XCTAssertNotNil(EnteredMealAdmission.refusal(mealDate: t0, now: now, bolusSinceMeal: nil, lastSend: nil))
        XCTAssertNotNil(EnteredMealAdmission.refusal(mealDate: t0, now: now, bolusSinceMeal: 0, lastSend: t0.addingTimeInterval(10)))
        XCTAssertNil(EnteredMealAdmission.refusal(mealDate: t0, now: now, bolusSinceMeal: 0, lastSend: t0.addingTimeInterval(-600)))
    }

    func testRefusalsDoNotLookLikeSecondMeal() {
        let text = EnteredMealAdmission.refusal(mealDate: t0, now: t0.addingTimeInterval(200), bolusSinceMeal: 0, lastSend: nil) ?? ""
        XCTAssertFalse(text.contains("30 min"))
    }

    func testCountdownSuspendsThenExpires() {
        XCTAssertFalse(EnteredMealAdmission.suspendsAutoSend(countdownSince: nil, now: t0))
        XCTAssertTrue(EnteredMealAdmission.suspendsAutoSend(countdownSince: t0, now: t0.addingTimeInterval(60)))
        XCTAssertFalse(EnteredMealAdmission.suspendsAutoSend(countdownSince: t0, now: t0.addingTimeInterval(121)))
    }

    func testEpisodeTotalIsCappedAndSurplusKept() throws {
        let e = AutoMealEpisode(moment: .lunch, mealTime: t0, start: t0, estimatedUnits: 6, baselineGlucose: 150)
        let r = try XCTUnwrap(AutoMealDosing.incorporating(e, totalUnits: 14, mealDate: t0, carbEntryID: UUID(), now: t0, maxBolus: 10))
        XCTAssertEqual(r.estimatedUnits, 10)
        XCTAssertEqual(r.surplusUnits, 4)
        let big = try XCTUnwrap(AutoMealDosing.incorporating(e, totalUnits: 40, mealDate: t0, carbEntryID: UUID(), now: t0, maxBolus: 30))
        XCTAssertEqual(big.estimatedUnits, 25)
        XCTAssertEqual(big.surplusUnits, 15)
        let ok = try XCTUnwrap(AutoMealDosing.incorporating(e, totalUnits: 8, mealDate: t0, carbEntryID: UUID(), now: t0, maxBolus: 10))
        XCTAssertNil(ok.surplusUnits)
        XCTAssertNil(AutoMealDosing.incorporating(e, totalUnits: 8, mealDate: t0, carbEntryID: UUID(), now: t0, maxBolus: nil))
        XCTAssertNil(AutoMealCeiling.cap(maxBolus: .nan))
        XCTAssertEqual(AutoMealCeiling.surplusIsCurrent(r, now: t0.addingTimeInterval(3600)), 4)
        XCTAssertNil(AutoMealCeiling.surplusIsCurrent(r, now: t0.addingTimeInterval(4 * 3600)))
    }

    func testOffMealUsesGeneralInsulinOnBoardLimit() {
        let now = t0
        XCTAssertNotNil(MealAutomaticPolicy.refusal(mode: .closed, units: 2, insulinOnBoard: 9, now: now,
                                                   timeZone: TimeZone(identifier: "Europe/Paris")!,
                                                   insulinOnBoardLimit: AutoMealDosing.generalInsulinOnBoardLimit))
    }
}
