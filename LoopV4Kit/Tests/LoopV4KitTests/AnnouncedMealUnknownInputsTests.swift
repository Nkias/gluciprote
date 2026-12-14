import XCTest
@testable import LoopV4Kit

/// Rapport Codex du 14/12 : insuline active inconnue ou recommandation illisible, jamais comptées comme zéro.
final class AnnouncedMealUnknownInputsTests: XCTestCase {
    private func total(iob: Double?, reco: Double?) -> Double {
        let now = Date()
        return AnnouncedMeal.plan(type: .usual, reference: AnnouncedMealReference(moment: .lunch, carbs: 60),
                                  settings: .default, carbRatio: 10, sensitivity: 40, glucose: 150, glucoseDate: now,
                                  insulinOnBoard: iob, loopRecommendation: reco, now: now).totalUnits
    }

    func testUnknownInsulinOnBoardGivesZeroUnits() {
        XCTAssertEqual(total(iob: nil, reco: 1000), 0)
        XCTAssertEqual(total(iob: .nan, reco: 1000), 0)
        XCTAssertGreaterThan(total(iob: 0, reco: 1000), 0)
    }

    func testMissingLoopRecommendationGivesZeroUnitsWithReason() {
        let now = Date()
        let plan = AnnouncedMeal.plan(type: .usual, reference: AnnouncedMealReference(moment: .lunch, carbs: 60),
                                      settings: .default, carbRatio: 10, sensitivity: 40, glucose: 150, glucoseDate: now,
                                      insulinOnBoard: 0, loopRecommendation: nil, now: now)
        XCTAssertEqual(plan.totalUnits, 0)
        XCTAssertTrue(plan.reason.contains("recommandation indisponible"))
    }

    func testUnreadableLoopRecommendationGivesZeroUnits() {
        XCTAssertEqual(total(iob: 0, reco: .nan), 0)
        XCTAssertEqual(total(iob: 0, reco: -1), 0)
    }
}
