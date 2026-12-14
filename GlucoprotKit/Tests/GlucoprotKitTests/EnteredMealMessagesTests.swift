import XCTest
@testable import GlucoprotKit

final class EnteredMealMessagesTests: XCTestCase {
    func testTakeoverShowsRealDoses() {
        XCTAssertEqual(EnteredMealMessages.takeover(alreadySent: 0.7, remainder: 12.3, admitted: true),
                       "Déjà parti 0,7 U, envoi de 12,3 U dans 20 s")
    }

    func testTakeoverNothingSentYet() {
        XCTAssertEqual(EnteredMealMessages.takeover(alreadySent: 0, remainder: 5, admitted: true),
                       "Rien n'est encore parti, envoi de 5 U dans 20 s")
    }

    func testNotAdmittedNeverSaysSuccess() {
        let text = EnteredMealMessages.takeover(alreadySent: 0.7, remainder: 12.3, admitted: false)
        XCTAssertTrue(text.hasPrefix("Rien n'est parti"))
        XCTAssertFalse(text.contains("envoi de"))
        XCTAssertFalse(text.contains("dans 20 s"))
    }

    func testUnknownRemainderDoesNotInventADose() {
        let text = EnteredMealMessages.takeover(alreadySent: 0.7, remainder: nil, admitted: true)
        XCTAssertEqual(text, "Déjà parti 0,7 U, aucun envoi de plus prévu")
    }

    func testSurplusAppended() {
        let text = EnteredMealMessages.takeover(alreadySent: 5, remainder: 2, admitted: true, surplusText: "Reste 3 U à valider avec Face ID (écran Bolus).")
        XCTAssertTrue(text.hasSuffix(". Reste 3 U à valider avec Face ID (écran Bolus)."))
    }

    func testRefusedCause() {
        XCTAssertEqual(EnteredMealMessages.refused(cause: "glycémie trop basse"),
                       "Rien n'est parti. Aucune insuline envoyée : glycémie trop basse")
        XCTAssertEqual(EnteredMealMessages.refused(cause: "Aucune insuline envoyée : pompe injoignable"),
                       "Rien n'est parti. Aucune insuline envoyée : pompe injoignable")
    }

    func testPillSaysConfirmedSoFarJustAfterSaving() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(EnteredMealMessages.pillText(automaticEpisode: true, deliveredUnits: 0.7, mealDate: date,
                                                    now: date.addingTimeInterval(30), fallback: "x"),
                       "0,7 U confirmés, reste en cours")
        XCTAssertEqual(EnteredMealMessages.pillText(automaticEpisode: true, deliveredUnits: 13, mealDate: date,
                                                    now: date.addingTimeInterval(600), fallback: "x"), "13 U")
        XCTAssertEqual(EnteredMealMessages.pillText(automaticEpisode: false, deliveredUnits: 3, mealDate: date,
                                                    now: date, fallback: "x"), "x")
        XCTAssertEqual(EnteredMealMessages.pillText(automaticEpisode: true, deliveredUnits: nil, mealDate: date,
                                                    now: date, fallback: "inconnu"), "inconnu")
    }

    func testNoInsulinMessageCarriesRealReason() {
        XCTAssertEqual(EnteredMealPolicy.noInsulinText(reason: "Aucune insuline envoyée : Verrous : glycémie 70 (seuil 80)."),
                       "Aucune insuline envoyée : Verrous : glycémie 70 (seuil 80) ; glucides enregistrés dans Loop")
        XCTAssertEqual(EnteredMealPolicy.noInsulinText(reason: "Données de Loop trop anciennes ou illisibles : attends la prochaine boucle."),
                       "Aucune insuline envoyée : Données de Loop trop anciennes ou illisibles : attends la prochaine boucle ; glucides enregistrés dans Loop")
    }

    func testNoInsulinMessageDoesNotDoubleCarbsSuffixOrFallBack() {
        XCTAssertEqual(EnteredMealPolicy.noInsulinText(reason: "Dose recalculée refusée : Verrous : X. Glucides enregistrés dans Loop."),
                       "Aucune insuline envoyée : Dose recalculée refusée : Verrous : X ; glucides enregistrés dans Loop")
        XCTAssertEqual(EnteredMealPolicy.noInsulinText(reason: nil), EnteredMealPolicy.noInsulinCarbsInLoopText)
        XCTAssertEqual(EnteredMealPolicy.noInsulinText(reason: "  "), EnteredMealPolicy.noInsulinCarbsInLoopText)
    }

    func testFreshDataWaitingTextIsRecognizedAsHeld() {
        XCTAssertTrue(EnteredMealPolicy.isHeldWaiting("Dose en attente de la prochaine boucle de Loop"))
        XCTAssertTrue(EnteredMealPolicy.isHeldWaiting("en attente de la fin du bolus de 5 U, fin estimée vers 14:07"))
        XCTAssertFalse(EnteredMealPolicy.isHeldWaiting("Aucune insuline envoyée : Verrous"))
    }
}
