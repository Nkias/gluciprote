import XCTest
@testable import LoopV4Kit

/// Bolus en cours : durée 3 min + 0,7 min par unité, arrondie à la minute (demi-minute vers le haut).
final class BolusInProgressTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func minutes(_ units: Double) -> Double {
        BolusInProgress.estimatedEnd(start: start, units: units).timeIntervalSince(start) / 60
    }

    func testSmallBolusIsStartPlusThreeMinutes() { XCTAssertEqual(minutes(0.1), 3) }
    func testFiveUnitsRoundsSixAndAHalfUp() { XCTAssertEqual(minutes(5), 7) }
    func testFifteenUnitsRoundsThirteenAndAHalfUp() { XCTAssertEqual(minutes(15), 14) }

    func testRoundingRuleIsNearestMinuteHalfUp() {
        XCTAssertEqual(BolusInProgress.roundedMinutes(units: 0), 3)
        XCTAssertEqual(BolusInProgress.roundedMinutes(units: 1), 4)   // 3,7
        XCTAssertEqual(BolusInProgress.roundedMinutes(units: 2), 4)   // 4,4
        XCTAssertEqual(BolusInProgress.roundedMinutes(units: 5), 7)   // 6,5 pile
        XCTAssertEqual(BolusInProgress.roundedMinutes(units: 15), 14) // 13,5 pile
    }

    func testNonFiniteOrNegativeUnitsAreRejected() {
        for units in [Double.nan, .infinity, -.infinity, -0.5] {
            XCTAssertNil(BolusInProgress.validatedRoundedMinutes(units: units))
            XCTAssertEqual(BolusInProgress.roundedMinutes(units: units), 3)
        }
        XCTAssertEqual(BolusInProgress.validatedRoundedMinutes(units: 0), 3)
    }

    func testRoundingOnEitherSideOfHalfMinute() {
        XCTAssertEqual(minutes(4.99), 6)
        XCTAssertEqual(minutes(5.00), 7)
        XCTAssertEqual(minutes(5.01), 7)
    }

    func testTextUsesFrenchDecimalAndLocalTime() {
        let text = BolusInProgress.text(units: 2.5, start: start, timeZone: paris)
        let end = BolusInProgress.estimatedEnd(start: start, units: 2.5)
        XCTAssertEqual(text, "bolus de 2,5 U en cours, fin estimée vers \(LoopActions.time(end, paris))")
        XCTAssertTrue(BolusInProgress.text(units: 5, start: start, timeZone: paris).hasPrefix("bolus de 5 U en cours, fin estimée vers "))
    }

    func testWaitingTextFollowsStoryWording() {
        let end = BolusInProgress.estimatedEnd(start: start, units: 5)
        XCTAssertEqual(BolusInProgress.waitingText(units: 5, start: start, timeZone: paris),
                       "en attente de la fin du bolus de 5 U, fin estimée vers \(LoopActions.time(end, paris))")
    }
}
