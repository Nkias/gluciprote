import XCTest
@testable import LoopV4Kit

final class PendingRemainderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func make(proposal: UUID? = nil, episode: UUID = UUID()) -> PendingRemainder {
        PendingRemainder(episodeID: episode, proposalID: proposal, closeReason: .remainderSent, title: "Reste du repas",
                         previousEstimate: 8, previousEnded: nil, previousEndReason: nil, since: t0)
    }

    func testIntentBlocksSecondRemainderUntilResolved() {
        let ep = UUID(), prop = UUID()
        XCTAssertFalse(PendingRemainder.intentBlocks(nil, episodeID: ep, currentProposalID: nil))
        XCTAssertTrue(PendingRemainder.intentBlocks(make(episode: ep), episodeID: ep, currentProposalID: nil), "proposition en création")
        XCTAssertTrue(PendingRemainder.intentBlocks(make(proposal: prop, episode: ep), episodeID: ep, currentProposalID: prop))
        XCTAssertFalse(PendingRemainder.intentBlocks(make(proposal: prop, episode: ep), episodeID: ep, currentProposalID: UUID()), "proposition refusée ou expirée : périmée")
        XCTAssertFalse(PendingRemainder.intentBlocks(make(proposal: prop, episode: ep), episodeID: ep, currentProposalID: nil))
        XCTAssertFalse(PendingRemainder.intentBlocks(make(proposal: prop), episodeID: ep, currentProposalID: prop), "autre épisode")
    }

    func testCarbReservationExpiry() {
        XCTAssertFalse(CarbReservationClock.isExpired(since: t0, now: t0.addingTimeInterval(299), timeout: 300))
        XCTAssertTrue(CarbReservationClock.isExpired(since: t0, now: t0.addingTimeInterval(300), timeout: 300))
        XCTAssertTrue(CarbReservationClock.isExpired(since: t0, now: t0.addingTimeInterval(-1), timeout: 300))
    }

    func testCarbAttachGateHoldsUntilFinish() {
        var gate = CarbAttachGate()
        XCTAssertFalse(gate.isHolding(now: t0))
        gate.begin(now: t0)
        XCTAssertTrue(gate.isHolding(now: t0.addingTimeInterval(30)), "rattachement avant toute clôture rejouée")
        XCTAssertFalse(gate.isHolding(now: t0.addingTimeInterval(CarbAttachGate.timeout)), "filet")
        gate.finish()
        XCTAssertFalse(gate.isHolding(now: t0.addingTimeInterval(1)))
    }

    func testMealImportHoldsDuringEpisode() {
        XCTAssertTrue(MealImportPolicy.mayAddCarbs(episodeActive: false, appEstimateExists: false))
        XCTAssertFalse(MealImportPolicy.mayAddCarbs(episodeActive: true, appEstimateExists: false))
        XCTAssertFalse(MealImportPolicy.mayAddCarbs(episodeActive: false, appEstimateExists: true))
    }

    func testCarbAttachGateTimerReleasesOnlyItsOwnLock() {
        var gate = CarbAttachGate()
        let first = gate.begin(now: t0)
        gate.finish()
        let second = gate.begin(now: t0.addingTimeInterval(10))
        XCTAssertFalse(gate.finish(generation: first), "le minuteur du premier verrou ne libère pas le second")
        XCTAssertTrue(gate.isHolding(now: t0.addingTimeInterval(11)))
        XCTAssertTrue(gate.finish(generation: second))
        XCTAssertFalse(gate.isHolding(now: t0.addingTimeInterval(11)))
    }

    func testWriteFailureNeverOpensAttachLock() {
        XCTAssertFalse(CarbReplacementOutcome.opensAttachLock(written: false, reservationCurrent: true))
        XCTAssertFalse(CarbReplacementOutcome.opensAttachLock(written: true, reservationCurrent: false))
        XCTAssertTrue(CarbReplacementOutcome.opensAttachLock(written: true, reservationCurrent: true))
    }

    func testMealImportHoldsWithEstimateAfterClosure() {
        // Épisode clos mais estimation de l'app encore dans l'état : rien n'est ajouté.
        XCTAssertFalse(MealImportPolicy.mayAddCarbs(episodeActive: false, appEstimateExists: true))
        XCTAssertFalse(MealImportPolicy.mayAddCarbs(episodeActive: false, appEstimateExists: nil), "doute : rien n'est ajouté")
    }

    func testEstimateProtectionBounds() {
        let duration = EstimateProtection.duration   // fenêtre de reprise + marge, constante réelle
        XCTAssertEqual(duration, 9 * 3600)
        XCTAssertTrue(EstimateProtection.protects(ended: nil, now: t0, duration: duration))
        XCTAssertTrue(EstimateProtection.protects(ended: t0, now: t0.addingTimeInterval(4 * 3600), duration: duration), "4 h")
        XCTAssertTrue(EstimateProtection.protects(ended: t0, now: t0.addingTimeInterval(8 * 3600 + 1), duration: duration), "juste après 8 h")
        XCTAssertTrue(EstimateProtection.protects(ended: t0, now: t0.addingTimeInterval(9 * 3600 - 1), duration: duration), "9 h moins 1 s")
        XCTAssertFalse(EstimateProtection.protects(ended: t0, now: t0.addingTimeInterval(9 * 3600), duration: duration), "9 h pile")
    }

    func testLateEntryNeverOverwritesAndBothProtected() throws {
        let d = EstimateProtection.duration
        let first = ProtectedEstimate(entryID: UUID(), episodeID: UUID(), date: t0)
        let late = ProtectedEstimate(entryID: UUID(), episodeID: UUID(), date: t0.addingTimeInterval(600))
        let list = EstimateProtection.appending([first], late, now: t0.addingTimeInterval(600), duration: d)
        XCTAssertEqual(list, [first, late])
        // Persistance : la liste survit à l'encodage JSON de l'état.
        let decoded = try JSONDecoder().decode([ProtectedEstimate].self, from: JSONEncoder().encode(list))
        XCTAssertEqual(decoded, list)
        XCTAssertTrue(EstimateProtection.listProtects(decoded, now: t0.addingTimeInterval(d), duration: d), "la tardive protège encore")
        XCTAssertFalse(EstimateProtection.listProtects(decoded, now: t0.addingTimeInterval(d + 600), duration: d), "toutes purgeables")
        // Purge des anciennes à l'ajout, doublon d'entrée non répété.
        let purged = EstimateProtection.appending(decoded, late, now: t0.addingTimeInterval(d + 599), duration: d)
        XCTAssertEqual(purged, [late])
        XCTAssertFalse(EstimateProtection.listProtects(nil, now: t0, duration: d))
    }

    func testProtectionWithoutUUIDBlocksNearMeals() {
        let d = EstimateProtection.duration
        let meal = t0.addingTimeInterval(-3600)
        let noID = ProtectedEstimate(entryID: nil, episodeID: nil, date: t0, mealDate: meal)
        let list = EstimateProtection.appending(nil, noID, now: t0, duration: d)
        XCTAssertTrue(EstimateProtection.listBlocks(list, mealDate: meal.addingTimeInterval(600), now: t0, duration: d))
        XCTAssertFalse(EstimateProtection.listBlocks(list, mealDate: meal.addingTimeInterval(4 * 3600), now: t0, duration: d), "repas lointain")
        XCTAssertFalse(EstimateProtection.listBlocks(list, mealDate: meal, now: t0.addingTimeInterval(d), duration: d), "protection finie")
        let unknownTime = ProtectedEstimate(entryID: nil, episodeID: nil, date: t0)
        XCTAssertTrue(EstimateProtection.listBlocks([unknownTime], mealDate: meal, now: t0, duration: d), "heure inconnue : tout est bloqué")
        // Deux entrées sans UUID ne s'écrasent pas.
        XCTAssertEqual(EstimateProtection.appending([noID], unknownTime, now: t0, duration: d).count, 2)
    }

    /// Raisonnement : toute estimation perdue a été créée avant le démarrage, pour un repas daté au plus de ce moment
    /// (l'éditeur de repas interdit les dates futures). Le doublon n'est repris que tant que `now < date + fenêtre de reprise`.
    /// Cette échéance (démarrage + 8 h au plus tard) est avant la fin de la protection d'un état illisible (démarrage + 9 h).
    func testUnreadableProtectionOutlastsEveryPossibleDuplicate() {
        let boot = t0
        let latestMealDate = boot   // repas daté au plus du démarrage
        let lastPossibleImport = latestMealDate.addingTimeInterval(EstimateProtection.resumeWindow)
        XCTAssertTrue(EstimateProtection.unreadableProtects(since: boot, now: lastPossibleImport, duration: EstimateProtection.duration))
        XCTAssertFalse(EstimateProtection.unreadableProtects(since: boot, now: boot.addingTimeInterval(EstimateProtection.duration),
                                                             duration: EstimateProtection.duration))
        XCTAssertLessThan(lastPossibleImport, boot.addingTimeInterval(EstimateProtection.duration))
    }

    func testProtectionRangeIncludesExactlyThreeHours() {
        let d = EstimateProtection.duration
        let meal = t0
        let list = [ProtectedEstimate(entryID: nil, episodeID: nil, date: t0, mealDate: meal)]
        XCTAssertTrue(EstimateProtection.listBlocks(list, mealDate: meal.addingTimeInterval(3 * 3600), now: t0, duration: d))
        XCTAssertTrue(EstimateProtection.listBlocks(list, mealDate: meal.addingTimeInterval(-3 * 3600), now: t0, duration: d))
        XCTAssertFalse(EstimateProtection.listBlocks(list, mealDate: meal.addingTimeInterval(3 * 3600 + 1), now: t0, duration: d))
    }

    func testUserEntryIsNeverBlockedByProtection() {
        // Saisie de l'utilisateur à 1 h d'une protection : importée (origine non estimée), même avec un doute sur l'état.
        XCTAssertTrue(MealImportPolicy.mayAddCarbs(episodeActive: true, appEstimateExists: true, fromAppEstimate: false))
        XCTAssertTrue(MealImportPolicy.mayAddCarbs(episodeActive: false, appEstimateExists: nil, fromAppEstimate: false))
        XCTAssertFalse(MealImportPolicy.mayAddCarbs(episodeActive: false, appEstimateExists: true, fromAppEstimate: true))
    }

    func testDedupOnlyComparesSameOrigin() {
        let app = UUID(), other = UUID()
        let ids: Set<UUID> = [app]
        // Saisie de l'utilisateur de même quantité à 1 min d'une estimation de l'app : jamais rapprochée, elle s'additionne.
        XCTAssertFalse(CarbEntryMatch.matches(entryID: app, appEstimateIDs: ids, fromAppEstimate: false, timeDelta: 30, carbsDelta: 0))
        // Entrée Loop d'origine inconnue : seulement strictement identique.
        XCTAssertTrue(CarbEntryMatch.matches(entryID: other, appEstimateIDs: ids, fromAppEstimate: false, timeDelta: 30, carbsDelta: 0))
        XCTAssertFalse(CarbEntryMatch.matches(entryID: other, appEstimateIDs: ids, fromAppEstimate: false, timeDelta: 120, carbsDelta: 0))
        XCTAssertFalse(CarbEntryMatch.matches(entryID: nil, appEstimateIDs: ids, fromAppEstimate: false, timeDelta: 0, carbsDelta: 0.3))
        // Sens inverse : une estimation de l'app n'est rapprochée que de ses identifiants.
        XCTAssertTrue(CarbEntryMatch.matches(entryID: app, appEstimateIDs: ids, fromAppEstimate: true, timeDelta: 150, carbsDelta: 0.2))
        XCTAssertFalse(CarbEntryMatch.matches(entryID: other, appEstimateIDs: ids, fromAppEstimate: true, timeDelta: 0, carbsDelta: 0))
        XCTAssertFalse(CarbEntryMatch.matches(entryID: nil, appEstimateIDs: ids, fromAppEstimate: true, timeDelta: 0, carbsDelta: 0))
    }

    func testDedupExactBounds() {
        let app = UUID(), other = UUID()
        let ids: Set<UUID> = [app]
        func m(_ id: UUID, _ est: Bool, _ t: Double, _ c: Double) -> Bool {
            CarbEntryMatch.matches(entryID: id, appEstimateIDs: ids, fromAppEstimate: est, timeDelta: t, carbsDelta: c)
        }
        // l'utilisateur : 1 min (60 s) et 0,01 g.
        XCTAssertTrue(m(other, false, 59.9, 0))
        XCTAssertFalse(m(other, false, 60, 0))
        XCTAssertFalse(m(other, false, -60, 0))
        XCTAssertTrue(m(other, false, 0, 0.005))
        XCTAssertFalse(m(other, false, 0, 0.01))
        XCTAssertFalse(m(other, false, 0, -0.01))
        // Estimation de l'app : 3 min (180 s) et 0,5 g.
        XCTAssertTrue(m(app, true, 179.9, 0))
        XCTAssertFalse(m(app, true, 180, 0))
        XCTAssertFalse(m(app, true, -180, 0))
        XCTAssertTrue(m(app, true, 0, 0.49))
        XCTAssertFalse(m(app, true, 0, 0.5))
        XCTAssertFalse(m(app, true, 0, -0.5))
    }

    func testUnreadableStateProtects() {
        XCTAssertFalse(EstimateProtection.unreadableProtects(since: nil, now: t0, duration: 100))
        XCTAssertTrue(EstimateProtection.unreadableProtects(since: t0, now: t0.addingTimeInterval(99), duration: 100))
        XCTAssertFalse(EstimateProtection.unreadableProtects(since: t0, now: t0.addingTimeInterval(100), duration: 100))
    }

    func testExpiryBounds() {
        let p = make()
        XCTAssertFalse(p.isExpired(now: t0.addingTimeInterval(PendingRemainder.timeout - 1)))
        XCTAssertTrue(p.isExpired(now: t0.addingTimeInterval(PendingRemainder.timeout)))
        XCTAssertTrue(p.isExpired(now: t0.addingTimeInterval(-1)), "horloge qui recule : incertain")
    }

    func testLateAnswerOnlyResolvesItsOwnRequest() {
        let first = UUID(), second = UUID()
        let p = make(proposal: second)
        XCTAssertTrue(p.matches(proposalID: second))
        XCTAssertFalse(p.matches(proposalID: first))
        XCTAssertFalse(make(proposal: nil).matches(proposalID: first))
    }

    // GLUCIPROTE: semi-fermée, un reste d'un autre épisode bloque aussi toute nouvelle intention.
    func testNewIntentBlockedByAnyPendingRemainderWhateverTheEpisode() {
        let p = make(episode: UUID())
        XCTAssertTrue(PendingRemainder.blocksNewIntent(p))
        XCTAssertFalse(PendingRemainder.blocksNewRequest(p, episodeID: UUID()), "la règle par épisode reste inchangée")
        XCTAssertFalse(PendingRemainder.blocksNewIntent(nil))
    }

    func testNoNewRequestWhileOnePendingForTheEpisode() {
        let episode = UUID()
        let p = make(episode: episode)
        XCTAssertTrue(PendingRemainder.blocksNewRequest(p, episodeID: episode))
        XCTAssertTrue(PendingRemainder.blocksNewRequest(p, episodeID: nil))
        XCTAssertFalse(PendingRemainder.blocksNewRequest(p, episodeID: UUID()))
        XCTAssertFalse(PendingRemainder.blocksNewRequest(nil, episodeID: episode))
    }

    func testSurvivesRestartThroughCodable() throws {
        let p = make(proposal: UUID())
        let back = try JSONDecoder().decode(PendingRemainder.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }

    func testUnknownEndReasonDecodesAsUncertainAndBlocksRemainder() throws {
        let r = try JSONDecoder().decode(AutoMealDosing.EndReason.self, from: Data("\"futureValue\"".utf8))
        XCTAssertEqual(r, .uncertain)
        XCTAssertTrue(r.blocksRemainder)
        let known = try JSONDecoder().decode(AutoMealDosing.EndReason.self, from: Data("\"noRise\"".utf8))
        XCTAssertEqual(known, .noRise)
        XCTAssertFalse(known.blocksRemainder)
    }

    func testClosingReasonsThatNeverAllowARemainder() {
        for r in [AutoMealDosing.EndReason.mealEntered, .userBolus, .remainderSent, .uncertain, .complete] {
            XCTAssertTrue(r.blocksRemainder, "\(r)")
        }
    }

    func testOptionalCloseReasonRoundTrips() throws {
        var p = make(proposal: UUID())
        p.closeReason = nil
        let back = try JSONDecoder().decode(PendingRemainder.self, from: JSONEncoder().encode(p))
        XCTAssertNil(back.closeReason)
    }
}

// GLUCIPROTE: règle de doute du dédoublonnage des glucides.
final class CarbDuplicateDoubtTests: XCTestCase {
    func testUnknownOriginIsDoubtful() {
        XCTAssertTrue(CarbDuplicateDoubt.isDoubtful(matchedEntryID: UUID(), appEstimateIDs: [], attachedEntryIDs: [], fromAppEstimate: false))
        XCTAssertTrue(CarbDuplicateDoubt.isDoubtful(matchedEntryID: nil, appEstimateIDs: [], attachedEntryIDs: [], fromAppEstimate: false))
    }
    func testAttachedEntryIsNotDoubtful() {
        let id = UUID()
        XCTAssertFalse(CarbDuplicateDoubt.isDoubtful(matchedEntryID: id, appEstimateIDs: [], attachedEntryIDs: [id], fromAppEstimate: false))
    }
    func testAppEstimateIsNotDoubtful() {
        let id = UUID()
        XCTAssertFalse(CarbDuplicateDoubt.isDoubtful(matchedEntryID: id, appEstimateIDs: [id], attachedEntryIDs: [], fromAppEstimate: false))
        XCTAssertFalse(CarbDuplicateDoubt.isDoubtful(matchedEntryID: UUID(), appEstimateIDs: [], attachedEntryIDs: [], fromAppEstimate: true))
    }
    func testWarningOnlyOncePerMeal() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let key = CarbDuplicateDoubt.warningKey(mealDate: date, carbs: 45)
        let first = CarbDuplicateDoubt.recordingWarning(key, in: [])
        XCTAssertEqual(first, [key])
        XCTAssertNil(CarbDuplicateDoubt.recordingWarning(key, in: first ?? []))
        XCTAssertNotEqual(key, CarbDuplicateDoubt.warningKey(mealDate: date, carbs: 46))
        XCTAssertEqual(key, CarbDuplicateDoubt.warningKey(mealDate: date.addingTimeInterval(20), carbs: 45))
    }
    func testWarningListIsBounded() {
        let keys = (0..<60).map { "k\($0)" }
        XCTAssertEqual(CarbDuplicateDoubt.recordingWarning("new", in: keys)?.count, 50)
    }
    func testBody() {
        XCTAssertTrue(CarbDuplicateDoubt.warningBody(carbs: 45, time: "12:30").hasPrefix("Repas de 45 g à 12:30 non ajouté"))
    }
}
