import XCTest
@testable import LoopV4Kit

/// Reste à envoyer quand un repas est saisi pendant un repas automatique (point 59, non-régression du point 14).
final class EnteredMealRemainderTests: XCTestCase {
    private func compute(carbs: Double = 60, ratio: Double = 10, glucose: Double? = 160, target: Double = 110,
                          sensitivity: Double = 50, startIOB: Double? = 0.4, currentIOB: Double? = 3,
                          sent: Double = 2.5, forecast: Double? = 120, maxBolus: Double? = 30) -> EnteredMealRemainder {
        EnteredMealRemainderPolicy.compute(
            carbs: carbs, carbRatio: ratio, startGlucose: glucose, target: target, sensitivity: sensitivity,
            startInsulinOnBoard: startIOB, currentInsulinOnBoard: currentIOB, alreadySent: sent,
            forecastMinimum: forecast, maxBolus: maxBolus)
    }

    func testSpecExample() {
        let r = compute()
        XCTAssertEqual(r.total, 6.6, accuracy: 1e-9)
        XCTAssertEqual(r.remaining, 4.1, accuracy: 1e-9)
        XCTAssertFalse(r.closesEpisode)
        XCTAssertNil(r.reductionReason)
    }

    func testRealCurrentValuesAreIgnored() {
        // Ni l'insuline active du moment ni une glycémie de montée ne changent le résultat.
        XCTAssertEqual(compute(currentIOB: 12).remaining, 4.1, accuracy: 1e-9)
    }

    func testLunchOfTheEighthOfDecember() {
        // 13 U prévus (130 g, ratio 10, sans correction ni insuline active), 0,7 U partis : 12,3 U.
        let r = compute(carbs: 130, glucose: 110, startIOB: 0, sent: 0.7)
        XCTAssertEqual(r.total, 13, accuracy: 1e-9)
        XCTAssertEqual(r.remaining, 12.3, accuracy: 1e-9)
    }

    func testAlreadySentAboveTotalSendsNothingAndCloses() {
        let r = compute(sent: 7)
        XCTAssertEqual(r.remaining, 0)
        XCTAssertTrue(r.closesEpisode)
        let equal = compute(sent: 6.6)
        XCTAssertEqual(equal.remaining, 0)
        XCTAssertTrue(equal.closesEpisode)
    }

    func testForecastBelowSeventyReducesRemainder() {
        let r = compute(forecast: 60)
        // 10 mg/dL sous 70, sensibilité 50 : 0,2 U de moins.
        XCTAssertEqual(r.remaining, 3.9, accuracy: 1e-9)
        XCTAssertNotNil(r.reductionReason)
        XCTAssertEqual(compute(forecast: 70).remaining, 4.1, accuracy: 1e-9)
    }

    func testForecastReductionNeverGoesBelowZeroNorCloses() {
        let r = compute(sent: 6, forecast: 20)
        XCTAssertEqual(r.remaining, 0)
        XCTAssertFalse(r.closesEpisode)
    }

    func testMissingStartValuesDeductWholeCurrentInsulin() {
        let r = compute(glucose: nil, startIOB: nil, currentIOB: 3)
        // 6 (glucides) − 3 (insuline active actuelle) − 2,5 (déjà envoyé), correction ignorée.
        XCTAssertEqual(r.remaining, 0.5, accuracy: 1e-9)
        XCTAssertTrue(r.usedMissingStartValues)
        XCTAssertNotNil(r.reductionReason)
    }

    func testMissingInsulinEverywhereSendsNothing() {
        let r = compute(startIOB: nil, currentIOB: nil)
        XCTAssertEqual(r.remaining, 0)
        XCTAssertFalse(r.closesEpisode)
    }

    func testNegativeCorrectionLowersTotal() {
        XCTAssertEqual(compute(glucose: 60, sent: 0).total, 6 - 1 - 0.4, accuracy: 1e-9)
    }

    func testInvalidSettingsSendNothing() {
        XCTAssertEqual(compute(ratio: 0).remaining, 0)
        XCTAssertEqual(compute(sensitivity: 0).remaining, 0)
        XCTAssertEqual(compute(carbs: -1).remaining, 0)
    }

    func testCeilingSplitsSurplus() {
        let r = compute(carbs: 400, ratio: 10, glucose: 110, startIOB: 0, sent: 0, maxBolus: 30)
        XCTAssertEqual(r.remaining, 25, accuracy: 1e-9)
        XCTAssertEqual(r.surplus, 15, accuracy: 1e-9)
        XCTAssertEqual(compute(maxBolus: nil).remaining, 0)
    }
}
