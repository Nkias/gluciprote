import XCTest
@testable import LoopV4Kit

/// Caractérisation du rapprochement actuel. Ces résultats ne définissent pas la conduite à tenir.
final class MealImportTimingTests: XCTestCase {
    let photo = Date(timeIntervalSince1970: 1_800_000_000)
    func evaluate(offset: TimeInterval, delivery: Double?, busy: Bool = false) -> MealDoseMatch.Decision {
        let candidate = MealDoseMatch.Bolus(start: photo.addingTimeInterval(offset), programmed: 1, delivered: delivery)
        return MealDoseMatch.decide(units: 1, mealDate: photo, boluses: [candidate], bolusInProgress: busy)
    }
    func testPrebolusOutsideWindowIfPhotoTimeIsUsed() {
        XCTAssertEqual(evaluate(offset: -25*60, delivery: 1), .missing)
    }
    func testOriginalTimeMatches() {
        XCTAssertEqual(evaluate(offset: 0, delivery: 1), .alreadyThere)
    }
    func testEqualProgrammedAmountWithinWindowCannotDistinguishPurpose() {
        XCTAssertEqual(evaluate(offset: -300, delivery: nil), .alreadyThere)
        XCTAssertEqual(evaluate(offset: -301, delivery: 1), .missing)
    }
    func testInProgressWaits() {
        XCTAssertEqual(evaluate(offset: -25*60, delivery: nil, busy: true), .wait)
    }
}
