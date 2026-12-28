import XCTest
@testable import GlucoprotKit

final class EnteredMealMessagesTests: XCTestCase {
    func testTakeoverShowsRealDoses() {
        XCTAssertEqual(EnteredMealMessages.takeover(alreadySent: 0.7, remainder: 12.3, admitted: true),
                       "Déjà parti 0,7 U, envoi de 12,3 U dans 12 s")
    }

    /// V103 : le texte figé « dans 20 s » décompte, puis dit ce que Loop attend.
    func testTakeoverCountsDown() {
        func text(_ seconds: Int) -> String { EnteredMealMessages.takeover(alreadySent: 0.7, remainder: 12.3, admitted: true, seconds: seconds) }
        XCTAssertEqual(text(3), "Déjà parti 0,7 U, envoi de 12,3 U dans 3 s")
        XCTAssertEqual(text(0), "Déjà parti 0,7 U, envoi de 12,3 U dès que Loop a recalculé, après la fin de tout bolus en cours")
    }

    @MainActor
    func testTakeoverBannerMovesAndStaysClosedOnceDismissed() async throws {
        let delivery = EnteredMealDelivery()
        delivery.showTakeover(alreadySent: 1, remainder: 2, admitted: true, surplusText: nil)
        XCTAssertEqual(delivery.message, "Déjà parti 1 U, envoi de 2 U dans 12 s")
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertEqual(delivery.message, "Déjà parti 1 U, envoi de 2 U dans 10 s")
        delivery.message = nil
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(delivery.message)
    }

    /// Après les 12 s : la raison lue dans Loop, puis le résultat ; le bandeau se ferme si la saisie est close.
    @MainActor
    func testTakeoverBannerFollowsLoopAfterTheDelay() async throws {
        let delivery = EnteredMealDelivery()
        var state: (text: String, settled: Bool)? = ("Envoi de 2 U : attend la fin du bolus en cours, vers 12:41", false)
        delivery.showTakeover(alreadySent: 1, remainder: 2, admitted: true, surplusText: nil, status: { state })
        try await Task.sleep(for: .seconds(14))
        XCTAssertEqual(delivery.message, "Déjà parti 1 U. Envoi de 2 U : attend la fin du bolus en cours, vers 12:41")
        state = ("Reste de 2 U envoyé", true)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(delivery.message, "Déjà parti 1 U. Reste de 2 U envoyé")
        state = nil
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(delivery.message, "Déjà parti 1 U. Reste de 2 U envoyé", "résultat gardé")
    }

    func testDelayIsTwelveSeconds() {
        func decide(_ elapsed: TimeInterval) -> EnteredMealPolicy.Action {
            EnteredMealPolicy.decide(mode: .closed, activeEpisode: false, cumulativeNetUnits: 5, alreadySent: 0, elapsed: elapsed)
        }
        XCTAssertEqual(decide(0), .countdown(12))
        XCTAssertEqual(decide(11.9), .countdown(1))
        XCTAssertEqual(decide(12), .send)
    }

    func testTakeoverNothingSentYet() {
        XCTAssertEqual(EnteredMealMessages.takeover(alreadySent: 0, remainder: 5, admitted: true),
                       "Rien n'est encore parti, envoi de 5 U dans 12 s")
    }

    func testNotAdmittedNeverSaysSuccess() {
        let text = EnteredMealMessages.takeover(alreadySent: 0.7, remainder: 12.3, admitted: false)
        XCTAssertTrue(text.hasPrefix("Rien n'est parti"))
        XCTAssertFalse(text.contains("envoi de"))
        XCTAssertFalse(text.contains("dans 12 s"))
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

    /// (V104) Duo ou carré déjà lancé : jamais « Aucune insuline envoyée », jamais la question « second repas ».
    func testSplitAlreadyTakenKeepsItsReason() {
        let text = "Ce repas a déjà un bolus en plusieurs envois : 6 U. Aucune dose n'est ajoutée."
        XCTAssertTrue(EnteredMealPolicy.isSplitAlreadyTaken(text))
        XCTAssertEqual(EnteredMealPolicy.noInsulinText(reason: text), text + " Glucides enregistrés dans Loop.")
        XCTAssertEqual(EnteredMealPolicy.decide(mode: .closed, activeEpisode: false, cumulativeNetUnits: 6, alreadySent: 0,
                                                refusal: text), .refused)
        XCTAssertFalse(EnteredMealPolicy.isHeldWaiting(text))
    }

    func testFreshDataWaitingTextIsRecognizedAsHeld() {
        XCTAssertTrue(EnteredMealPolicy.isHeldWaiting("Dose en attente de la prochaine boucle de Loop"))
        XCTAssertTrue(EnteredMealPolicy.isHeldWaiting("en attente de la fin du bolus de 5 U, fin estimée vers 14:07"))
        XCTAssertFalse(EnteredMealPolicy.isHeldWaiting("Aucune insuline envoyée : Verrous"))
    }
}
