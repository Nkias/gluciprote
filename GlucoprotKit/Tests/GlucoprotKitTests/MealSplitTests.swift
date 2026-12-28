import XCTest
@testable import GlucoprotKit

/// V104 : sélecteur Normal, Duo, Carré de l'écran Repas.
@MainActor
final class MealSplitTests: XCTestCase {
    func testSquareMinutesDefaultAndBounds() {
        XCTAssertEqual(MealSplitChoice.squareMinutes(stored: nil), 45)
        XCTAssertEqual(MealSplitChoice.squareMinutes(stored: 90), 90)
        XCTAssertEqual(MealSplitChoice.squareMinutes(stored: 10), 45)
        XCTAssertEqual(MealSplitChoice.squareMinutes(stored: 500), 180)
        XCTAssertEqual(MealSplitChoice.initial, .normal)
    }

    func testDefaultBridgeNeverStartsASplit() async {
        let bridge: any GlucoprotLoopBridge = BareBridge()
        let check = await bridge.splitMealCheck(choice: .duo, units: 4, carbs: 40, durationMinutes: 45, since: nil)
        XCTAssertNotNil(check.refusal)
        let auth = await bridge.authenticateSplitMeal("essai")
        XCTAssertNotNil(auth)
        let start = await bridge.startSplitMeal(choice: .duo, units: 4, durationMinutes: 45, requestID: UUID(),
                                                since: .now, generation: 0)
        XCTAssertNotNil(start)
    }
}
