import XCTest
@testable import GlucoprotKit

/// Rejeu de la politique de l’éditeur uniquement. Aucune commande, image ou donnée réelle.
final class MealPhotoReplayTests: XCTestCase {
    let photo = Date(timeIntervalSince1970: 1_800_000_000)
    func prior(_ origin: LateMealCarbSource) -> LateMealReference {
        .init(date: photo.addingTimeInterval(-25 * 60), estimatedCarbs: 40, source: origin)
    }
    func testAnnouncementReplacedOnceForTwoItems() {
        let items: [Double] = [32, 18]
        let decision = LateMealPolicy.decide(mealDate: photo, carbs: items.reduce(0,+), references: [prior(.estimatedByApp)])
        XCTAssertEqual(decision.action, .replaceEstimatedCarbs)
        XCTAssertEqual(decision.carbsInLoop, 50)
        XCTAssertEqual(decision.insulinUnitsAdded, 0)
    }
    func testManualEntryIsAddedEvenIfUserIntendedSameMeal() {
        for origin in [LateMealCarbSource.enteredByUser, .unknown] {
            let decision = LateMealPolicy.decide(mealDate: photo, carbs: 50, references: [prior(origin)])
            XCTAssertEqual(decision.action, .add)
            XCTAssertEqual(decision.carbsInLoop, 90, "Comportement actuel à distinguer d’un remplacement explicite")
            XCTAssertEqual(decision.insulinUnitsAdded, 0)
        }
    }
    func testSeparateSnackPreservedOnReplacement() {
        let snack = LateMealReference(date: photo.addingTimeInterval(-3600), estimatedCarbs: 12, source: .enteredByUser)
        let decision = LateMealPolicy.decide(mealDate: photo, carbs: 50, references: [prior(.estimatedByApp), snack])
        XCTAssertEqual(decision.carbsInLoop, 62)
        XCTAssertEqual(decision.carbsToSend, 50)
        XCTAssertEqual(decision.insulinUnitsAdded, 0)
    }
    func testExplicitHistoryOnlyDoesNotSend() {
        let decision = LateMealPolicy.decide(mealDate: photo, carbs: 50, request: .withoutDose, references: [prior(.enteredByUser)])
        XCTAssertNil(decision.carbsToSend)
        XCTAssertEqual(decision.insulinUnitsAdded, 0)
    }
}

extension MealPhotoReplayTests {
    // Ces tests vérifient la branche choisie, sans appeler le connecteur ni le moteur de délivrance.
    func testOpenLoopReturnsToBolusScreen() {
        let action = EnteredMealPolicy.decide(mode: .open, activeEpisode: false, cumulativeNetUnits: 1, alreadySent: 0)
        XCTAssertEqual(action, .bolus)
    }
    func testClosedLoopWithActiveAnnouncementTakesOver() {
        let action = EnteredMealPolicy.decide(mode: .closed, activeEpisode: true, cumulativeNetUnits: 1, alreadySent: 1)
        guard case .incorporate = action else { return XCTFail("Reprise attendue") }
    }
    func testClosedLoopWithoutEpisodeUsesCountdownEvenWithEarlierAmount() {
        for amount in [0.0, 1.0] {
            let action = EnteredMealPolicy.decide(mode: .closed, activeEpisode: false, cumulativeNetUnits: 1, alreadySent: amount)
            guard case .countdown = action else { return XCTFail("Délai attendu") }
        }
    }
    func testUnknownDeliveryIsDisplayedDifferentlyFromZero() {
        XCTAssertNotEqual(EnteredMealPolicy.deliveryText(nil, digits: 2), EnteredMealPolicy.deliveryText(0, digits: 2))
    }
}

extension MealPhotoReplayTests {
    func testRecentEpisodeIsNotPresentedAsActiveOrConfirmed() {
        let ended = MealEpisodeNotice.text(sent: 1, active: false)
        XCTAssertTrue(ended.contains("terminé"))
        XCTAssertFalse(ended.contains("en cours"))
        XCTAssertTrue(ended.contains("ne confirme"))
        XCTAssertTrue(MealEpisodeNotice.text(sent: 1, active: true).contains("en cours"))
    }
}

extension MealPhotoReplayTests {
    func testMissingLoopReadingIsAnEstimateEvenWhenZero() {
        XCTAssertTrue(ActiveInsulinReading(value: 0, fromLoop: nil).usesEstimate)
        XCTAssertTrue(ActiveInsulinReading(value: 1, fromLoop: 0).usesEstimate)
        XCTAssertFalse(ActiveInsulinReading(value: 0, fromLoop: 0).usesEstimate)
    }
    func testDisplayDoesNotChangeSignedValue() {
        let reading = ActiveInsulinReading(value: -0.5, fromLoop: -0.5)
        XCTAssertFalse(reading.usesEstimate)
        XCTAssertEqual(ActiveInsulinDisplay.shown(reading.value), 0)
        XCTAssertEqual(reading.value, -0.5)
    }
}
