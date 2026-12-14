import XCTest
@testable import LoopV4Kit

/// « Je mange » : toute la dose en un geste, calculée sur les glucides (points 61 et 62).
final class AnnouncedMealWholeDoseTests: XCTestCase {
    private func units(carbs: Double = 60, glucose: Double? = 110, target: Double? = 110, iob: Double = 0) -> Double {
        AnnouncedMealWholeDose.units(carbs: carbs, carbRatio: 10, glucose: glucose, target: target,
                                     sensitivity: 50, insulinOnBoard: iob)
    }

    func testCarbsCorrectionAndInsulinOnBoard() {
        XCTAssertEqual(units(), 6, accuracy: 1e-9)
        XCTAssertEqual(units(glucose: 160, iob: 1), 6, accuracy: 1e-9)
    }

    func testFloorOfNinetyOnlyLowersCorrection() {
        // Cible 80 : correction brute +0 à 80 ; sous 90 elle est limitée par le plancher (glycémie − 90).
        let low = AnnouncedMealWholeDose.units(carbs: 60, carbRatio: 10, glucose: 85, target: 80,
                                               sensitivity: 50, insulinOnBoard: 0)
        XCTAssertEqual(low, 6 - 5.0 / 50, accuracy: 1e-9)
        // La dose n'est jamais retenue en part : une glycémie basse ne coupe pas les glucides.
        XCTAssertGreaterThan(units(glucose: 70), 4)
    }

    func testMoreAndLessMultiplyCarbs() {
        let more = AnnouncedMealWholeDose.units(carbs: 60, choice: .more, carbRatio: 10, glucose: 110, target: 110,
                                                sensitivity: 50, insulinOnBoard: 1)
        XCTAssertEqual(more, 7.8 - 1, accuracy: 1e-9)
        let less = AnnouncedMealWholeDose.units(carbs: 60, choice: .less, carbRatio: 10, glucose: 110, target: 110,
                                                sensitivity: 50, insulinOnBoard: 1)
        XCTAssertEqual(less, 4.2 - 1, accuracy: 1e-9)
    }

    func testUnknownTargetMeansNoCorrection() {
        XCTAssertEqual(units(glucose: 300, target: nil), 6, accuracy: 1e-9)
    }

    func testNeverNegative() {
        XCTAssertEqual(units(iob: 20), 0)
        XCTAssertEqual(units(carbs: 0), 0)
    }

    // MARK: plan

    private func plan(carbs: Double = 60, glucose: Double? = 120, iob: Double = 0, forecast: Double? = nil) -> AnnouncedMealPlan {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return AnnouncedMeal.plan(type: .usual, reference: AnnouncedMealReference(moment: .lunch, carbs: carbs),
                                  settings: .default, carbRatio: 10, sensitivity: 50, glucose: glucose,
                                  glucoseDate: now, insulinOnBoard: iob, loopRecommendation: 1000, now: now,
                                  target: 110, forecastMinimum: forecast)
    }

    func testPlanSendsWholeDoseInOneGesture() {
        let p = plan()
        XCTAssertEqual(p.totalUnits, 6.2, accuracy: 1e-9)
        XCTAssertEqual(p.firstUnits, p.totalUnits)
        XCTAssertFalse(p.requiresFaceID)
    }

    func testPlanAskFaceIDOverEighteenUnits() {
        XCTAssertFalse(plan(iob: 18).requiresFaceID)
        XCTAssertEqual(plan(iob: 18.1).faceIDReasons, [.highInsulinOnBoard])
    }

    func testPlanAskFaceIDOnLowGlucoseOrForecast() {
        XCTAssertEqual(plan(glucose: 80).faceIDReasons, [.lowGlucose])
        XCTAssertEqual(plan(forecast: 65).faceIDReasons, [.lowForecast])
    }

    func testPlanWithoutFreshGlucoseSendsNothing() {
        let p = plan(glucose: nil)
        XCTAssertEqual(p.totalUnits, 0)
        XCTAssertTrue(p.requiresFaceID)
    }
}
