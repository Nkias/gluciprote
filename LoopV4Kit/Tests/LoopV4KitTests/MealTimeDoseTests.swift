import XCTest
@testable import LoopV4Kit

final class MealTimeDoseTests: XCTestCase {
    func testFactorsAreAppliedAndRoundedDown() {
        XCTAssertEqual(MealTimeDose.scaled(base: 5, choice: .more, maxBolus: 10, mode: .semiClosed),
                       .init(units: 6.5, surplus: 0))
        XCTAssertEqual(MealTimeDose.scaled(base: 5, choice: .less, maxBolus: 10, mode: .closed),
                       .init(units: 3.5, surplus: 0))
    }

    func testLessNeverBelowZero() {
        let s = MealTimeDose.scaled(base: 0.05, choice: .less, maxBolus: 10, mode: .semiClosed)
        XCTAssertNotNil(s)
        XCTAssertGreaterThanOrEqual(s!.units, 0)
        XCTAssertNil(MealTimeDose.scaled(base: 0, choice: .less, maxBolus: 10, mode: .semiClosed))
        XCTAssertNil(MealTimeDose.scaled(base: -2, choice: .less, maxBolus: 10, mode: .semiClosed))
    }

    func testMoreIsBoundedByCeilingAndSurplusShown() {
        // 8 U x 1,3 = 10,4 U, bolus maximum 9 U : 9 U partent, 1,4 U de surplus affiché.
        let s = MealTimeDose.scaled(base: 8, choice: .more, maxBolus: 9, mode: .semiClosed)!
        XCTAssertEqual(s.units, 9)
        XCTAssertEqual(s.surplus, 1.4, accuracy: 0.001)
        // Jamais au-delà de 25 U, même si le bolus maximum est plus haut.
        let big = MealTimeDose.scaled(base: 24, choice: .more, maxBolus: 40, mode: .closed)!
        XCTAssertEqual(big.units, BolusCeiling.limit)
        XCTAssertGreaterThan(big.surplus, 0)
    }

    func testNothingInOpenLoopOrUnreadableCeiling() {
        XCTAssertNil(MealTimeDose.scaled(base: 5, choice: .more, maxBolus: 10, mode: .open))
        XCTAssertNil(MealTimeDose.scaled(base: 5, choice: .more, maxBolus: nil, mode: .closed))
        XCTAssertNil(MealTimeDose.scaled(base: .nan, choice: .more, maxBolus: 10, mode: .closed))
    }

    func testTexts() {
        XCTAssertEqual(MealTimeDose.sourceText(moment: .lunch, units: 4.5),
                       "Déjeuner habituel : 4,5 U proposées d'après tes habitudes")
        XCTAssertEqual(MealTimeDose.cardText(moment: .lunch, units: 4.5), "Déjeuner : 4,5 U d'après tes habitudes")
    }
}
