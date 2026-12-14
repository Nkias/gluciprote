import XCTest
@testable import LoopV4Kit

final class ClosedCorrectionPolicyTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: hour, minute: minute))!
    }

    private func decide(_ glucose: Double?, predicted: Double? = 250, correction: Double = 2, mealWindow: Bool = true,
                         sensitivity: Double = 20, iob: Double = 1, lastInjected: Date? = nil, now: Date,
                         mode: LoopMode = .closed) -> ClosedCorrectionPolicy.Decision {
        ClosedCorrectionPolicy.decide(mode: mode, glucose: glucose, predicted30: predicted, correction: correction,
                                      inMealWindow: mealWindow, sensitivity: sensitivity, insulinOnBoard: iob,
                                      lastInjected: lastInjected, now: now, timeZone: paris)
    }

    func testThresholdsDaytime() {
        let now = date(15)
        XCTAssertEqual(decide(189.9, now: now), .suggest(.belowThreshold(glucose: 189.9)))
        XCTAssertEqual(decide(190, now: now), .send(units: 2))
        XCTAssertEqual(decide(209.9, now: now), .send(units: 2))
        XCTAssertEqual(decide(300, now: now), .send(units: 2))
        XCTAssertEqual(ClosedCorrectionPolicy.automaticFrom, 190)
    }

    func testNoMoreProposalInClosedLoop() {
        for glucose in stride(from: 100.0, through: 400, by: 10) {
            XCTAssertNotEqual(decide(glucose, now: date(15)), .propose, "\(glucose)")
        }
    }

    func testAutomaticNeedsPredictionStillHigh() {
        XCTAssertEqual(decide(195, predicted: 175, now: date(15)), .withheld(.predictionLow(predicted: 175)))
        XCTAssertEqual(decide(195, predicted: 180, now: date(15)), .withheld(.predictionLow(predicted: 180)))
        XCTAssertEqual(decide(230, predicted: nil, now: date(15)), .withheld(.predictionUnknown))
        XCTAssertEqual(decide(230, predicted: .nan, now: date(15)), .withheld(.predictionUnknown))
        XCTAssertEqual(decide(195, predicted: 175, now: date(15)).withheldMessage,
                       "Aucune insuline envoyée : la glycémie devrait redescendre d'elle-même (prévue 175 mg/dL dans 30 min).")
    }

    func testNightIsAlwaysSuggestion() {
        XCTAssertEqual(decide(300, now: date(1)), .suggest(.night))
        XCTAssertEqual(decide(300, now: date(5, 59)), .suggest(.night))
        XCTAssertEqual(decide(300, now: date(6, 1)), .send(units: 2))
        XCTAssertEqual(ClosedCorrectionPolicy.Withheld.night.message,
                       "Aucune insuline envoyée : la nuit, rien ne part seul. Tu peux faire un bolus.")
    }

    func testOnlyClosedModeAutomates() {
        XCTAssertEqual(decide(300, now: date(13), mode: .semiClosed), .propose)
        XCTAssertEqual(decide(300, now: date(1), mode: .semiClosed), .propose)
        XCTAssertEqual(decide(150, now: date(13), mode: .semiClosed), .propose)
        XCTAssertEqual(decide(300, now: date(13), mode: .open), .propose)
    }

    func testUnknownGlucoseSendsNothing() {
        XCTAssertEqual(decide(nil, now: date(13)), .withheld(.glucoseUnknown))
        XCTAssertEqual(decide(.nan, now: date(13)), .withheld(.glucoseUnknown))
        XCTAssertEqual(decide(.infinity, now: date(13)), .withheld(.glucoseUnknown))
    }

    /// 06/12/2026, 10 h 46 : 193 mg/dL, Loop demande 1,5 U, prévue 210, insuline active 5,91 U : rien ne part, et la
    /// raison est l'insuline active.
    func testDecember6MorningInsulinOnBoardCovers() {
        let now = date(10, 46)
        let d = decide(193, predicted: 210, correction: 1.5, mealWindow: false, sensitivity: 40, iob: 5.91, now: now)
        XCTAssertEqual(d, .withheld(.insulinOnBoardCovers(insulinOnBoard: 5.91)))
        XCTAssertEqual(d.withheldMessage, "Aucune insuline envoyée : l'insuline active (5,9 U) couvre déjà la hausse.")
    }

    /// Dose possible : le texte annonce ce qui est parti.
    func testSentText() {
        XCTAssertEqual(ClosedCorrectionPolicy.sentText(units: 0.75, glucose: 193, predicted30: 210),
                       "0,75 U envoyés : glycémie 193 mg/dL, prévue 210 dans 30 min.")
        let d = decide(193, predicted: 210, correction: 0.75, mealWindow: true, sensitivity: 40, iob: 0.5, now: date(10, 46))
        XCTAssertEqual(d, .send(units: 0.75))
    }

    /// R7-bis : seule l'insuline réellement injectée espace deux corrections.
    func testSpacingCountsOnlyInjectedInsulin() {
        let first = date(10, 46)
        let later = date(10, 59)
        // Décision du 10 h 46 jamais envoyée : lastInjected nil, la correction de 10 h 59 part.
        XCTAssertEqual(decide(223, predicted: 230, correction: 4.15, lastInjected: nil, now: later), .send(units: 4.15))
        // Dose partie à 10 h 46 : 13 min plus tard, l'espacement de 15 min est respecté.
        let blocked = decide(223, predicted: 230, correction: 4.15, lastInjected: first, now: later)
        XCTAssertEqual(blocked, .withheld(.recentCorrection(minutes: 13)))
        XCTAssertEqual(blocked.withheldMessage, "Aucune insuline envoyée : une correction est partie il y a 13 min.")
        // 15 min pile : permis.
        XCTAssertEqual(decide(223, predicted: 230, correction: 4.15, lastInjected: first, now: date(11, 1)), .send(units: 4.15))
    }

    func testAutomaticUnits() {
        // Après repas : correction entière, 5 U au plus.
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 3, inMealWindow: true, glucose: 300, sensitivity: 20,
                                                             insulinOnBoard: 0), 3, accuracy: 1e-9)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 8, inMealWindow: true, glucose: 400, sensitivity: 20,
                                                             insulinOnBoard: 0), 5, accuracy: 1e-9)
        // Hors repas : 40 %, 2 U au plus.
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 3, inMealWindow: false, glucose: 300, sensitivity: 20,
                                                             insulinOnBoard: 0), 1.2, accuracy: 1e-9)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 8, inMealWindow: false, glucose: 400, sensitivity: 20,
                                                             insulinOnBoard: 0), 2, accuracy: 1e-9)
        // Plancher 110 : 220, sensibilité 20, 4 U actives → (220 − 110) ÷ 20 − 4 = 1,5 U.
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 4, inMealWindow: true, glucose: 220, sensitivity: 20,
                                                             insulinOnBoard: 4), 1.5, accuracy: 1e-9)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 4, inMealWindow: true, glucose: 220, sensitivity: 20,
                                                             insulinOnBoard: 6), 0)
        XCTAssertEqual(ClosedCorrectionPolicy.automaticUnits(correction: 4, inMealWindow: true, glucose: 220, sensitivity: 0,
                                                             insulinOnBoard: 0), 0)
    }

    func testMealWindowAndPrediction() {
        XCTAssertTrue(ClosedCorrectionPolicy.inMealWindow(lastMeal: date(12), now: date(13, 59)))
        XCTAssertFalse(ClosedCorrectionPolicy.inMealWindow(lastMeal: date(12), now: date(14)))
        XCTAssertFalse(ClosedCorrectionPolicy.inMealWindow(lastMeal: nil, now: date(14)))
        let points = [GlucosePoint(date: date(15, 25), mgdl: 200), GlucosePoint(date: date(15, 30), mgdl: 190)]
        XCTAssertEqual(ClosedCorrectionPolicy.predicted30(points, now: date(15)), 190)
        XCTAssertNil(ClosedCorrectionPolicy.predicted30(points, now: date(14)))
    }

    func testLastMealIgnoresFuture() {
        let meals = [MealRecord(date: date(8), carbs: 30, moment: .breakfast),
                     MealRecord(date: date(12), carbs: 50, moment: .lunch),
                     MealRecord(date: date(19), carbs: 60, moment: .dinner)]
        XCTAssertEqual(ClosedCorrectionPolicy.lastMeal(meals, now: date(13)), date(12))
        XCTAssertNil(ClosedCorrectionPolicy.lastMeal([], now: date(13)))
    }

}

private extension ClosedCorrectionPolicy.Decision {
    var withheldMessage: String? {
        if case .withheld(let why) = self { return why.message }
        return nil
    }
}
