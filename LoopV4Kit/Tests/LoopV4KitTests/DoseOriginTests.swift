import XCTest
@testable import LoopV4Kit

/// Origine d'un envoi : pas de 5 U, nuit et Face ID (points 58, 60, 61).
final class DoseOriginTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: hour, minute: minute))!
    }

    func testUserDecisionClassification() {
        for origin in [DoseOrigin.enteredMeal, .usualDoseAccepted, .iAmEating, .sendRemainder, .aboutToEat] {
            XCTAssertTrue(origin.isUserDecision, "\(origin)")
        }
        XCTAssertFalse(DoseOrigin.automaticMealPart.isUserDecision)
        XCTAssertFalse(DoseOrigin.automaticCorrection.isUserDecision)
    }

    func testStepBoundsAutomaticAndManual() {
        XCTAssertEqual(DoseOrigin.automaticMealPart.maximumStep, 5)
        XCTAssertNil(DoseOrigin.enteredMeal.maximumStep)
        XCTAssertFalse(DoseOrigin.automaticMealPart.exceedsSingleSend(units: 5))
        XCTAssertTrue(DoseOrigin.automaticMealPart.exceedsSingleSend(units: 5.01))
        XCTAssertFalse(DoseOrigin.enteredMeal.exceedsSingleSend(units: 5.01))
        XCTAssertFalse(DoseOrigin.sendRemainder.exceedsSingleSend(units: 25))
        XCTAssertTrue(DoseOrigin.sendRemainder.exceedsSingleSend(units: 25.1))
        XCTAssertTrue(DoseOrigin.enteredMeal.exceedsSingleSend(units: .nan))
    }

    func testCeilingOf25UnitsBounds() {
        XCTAssertFalse(BolusCeiling.exceeds(recent: 0, units: 25))
        XCTAssertTrue(BolusCeiling.exceeds(recent: 0, units: 25.1))
    }

    func testNightBlocksOnlyAutomatic() {
        XCTAssertTrue(DoseOrigin.automaticMealPart.nightBlocks(now: date(0), timeZone: paris))
        XCTAssertTrue(DoseOrigin.automaticCorrection.nightBlocks(now: date(5, 59), timeZone: paris))
        XCTAssertFalse(DoseOrigin.automaticMealPart.nightBlocks(now: date(6), timeZone: paris))
        for origin in DoseOrigin.allCases where origin.isUserDecision {
            XCTAssertFalse(origin.nightBlocks(now: date(0), timeZone: paris))
            XCTAssertFalse(origin.nightBlocks(now: date(5, 59), timeZone: paris))
        }
    }

    func testFaceIDInsulinOnBoardBounds() {
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: 18, glucose: 120, forecastMinimum: 100), [])
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: 18.1, glucose: 120, forecastMinimum: 100), [.highInsulinOnBoard])
    }

    func testFaceIDLowGlucoseAndForecast() {
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: 1, glucose: 90, forecastMinimum: nil), [])
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: 1, glucose: 89, forecastMinimum: nil), [.lowGlucose])
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: 1, glucose: 120, forecastMinimum: 70), [])
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: 1, glucose: 120, forecastMinimum: 69), [.lowForecast])
    }

    func testFaceIDUnknownValuesAskPrudently() {
        XCTAssertEqual(DoseOrigin.faceIDReasons(insulinOnBoard: nil, glucose: nil, forecastMinimum: nil),
                       [.unknownInsulinOnBoard, .unknownGlucose])
    }
}
