import XCTest
@testable import GlucoprotKit

/// V106 lot F : écran de quantité du repas habituel. La quantité reste entre 1 g et le maximum, au gramme.
final class HabitualMealQuantityTests: XCTestCase {
    func testStartingQuantityIsRoundedAndBounded() {
        XCTAssertEqual(HabitualMealQuantityView.bounded(61.4, maximum: 250), 61)
        XCTAssertEqual(HabitualMealQuantityView.bounded(0, maximum: 250), 1)
        XCTAssertEqual(HabitualMealQuantityView.bounded(-12, maximum: 250), 1)
        XCTAssertEqual(HabitualMealQuantityView.bounded(900, maximum: 250), 250)
        XCTAssertEqual(HabitualMealQuantityView.bounded(.nan, maximum: 250), 1)
        XCTAssertEqual(HabitualMealQuantityView.bounded(.infinity, maximum: 250), 1)
    }

    func testStepsStayWithinBounds() {
        XCTAssertEqual(HabitualMealQuantityView.stepped(61, by: 5, maximum: 250), 66)
        XCTAssertEqual(HabitualMealQuantityView.stepped(61, by: -1, maximum: 250), 60)
        XCTAssertEqual(HabitualMealQuantityView.stepped(3, by: -5, maximum: 250), 1)
        XCTAssertEqual(HabitualMealQuantityView.stepped(248, by: 5, maximum: 250), 250)
        XCTAssertEqual(HabitualMealQuantityView.stepped(61, by: 10, maximum: 250), 71)
        XCTAssertEqual(HabitualMealQuantityView.stepped(61, by: -10, maximum: 250), 51)
        XCTAssertEqual(HabitualMealQuantityView.stepped(245, by: 10, maximum: 250), 250)
        XCTAssertEqual(HabitualMealQuantityView.stepped(6, by: -10, maximum: 250), 1)
    }

    func testQuantityText() {
        XCTAssertEqual(HabitualMealQuantityView.text(61), "61 g")
        XCTAssertEqual(HabitualMealQuantityView.text(250), "250 g")
        // Valeurs démesurées ou illisibles : un texte borné, jamais de plantage.
        XCTAssertEqual(HabitualMealQuantityView.text(1e300), "9999 g")
        XCTAssertEqual(HabitualMealQuantityView.text(.infinity), "1 g")
        XCTAssertEqual(HabitualMealQuantityView.text(.nan), "1 g")
    }
}
