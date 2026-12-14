import XCTest
@testable import LoopV4Kit

/// Relecture finale de « Je mange » (05/12/2026) : C1, I1 à I4, M1, M2, M4.
final class JeMangeFinalFixTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0, day: Int = 5) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func plan(_ type: AnnouncedMealType = .usual, total: Double = 10, first: Double = 2) -> AnnouncedMealPlan {
        AnnouncedMealPlan(type: type, moment: .lunch, carbs: 60, totalUnits: total, firstUnits: first, reason: "")
    }

    private func takeOver(existing: AutoMealEpisode? = nil, type: AnnouncedMealType = .usual, plan: AnnouncedMealPlan? = nil,
                          sentFirst: Double = 2, firstDoseKnown: Bool = true, recentUserBolus: Double? = 0,
                          now: Date) -> AnnouncedTakeover {
        AnnouncedMeal.takeOver(existing: existing, type: type, plan: plan ?? self.plan(type), sentFirst: sentFirst,
                               carbsSaved: true, firstDoseKnown: firstDoseKnown, recentUserBolus: recentUserBolus,
                               glucose: 150, mode: .closed, pumpPiloted: true, senderReady: true, carbEntryID: UUID(),
                               now: now, timeZone: paris)
    }

    private func started(_ result: AnnouncedTakeover, file: StaticString = #filePath,
                         line: UInt = #line) -> AutoMealEpisode? {
        guard case .start(let episode, _) = result else {
            XCTFail("aucun épisode : \(result)", file: file, line: line)
            return nil
        }
        return episode
    }

    private func isNothing(_ result: AnnouncedTakeover) -> Bool {
        if case .nothing = result { return true }
        return false
    }

    private func series(from start: Date, values: [Double]) -> [GlucosePoint] {
        values.enumerated().map { GlucosePoint(date: start.addingTimeInterval(Double($0.offset) * 5 * 60), mgdl: $0.element) }
    }

    /// Lecteur de bolus factice : somme des doses datées dans ]since, until].
    private func reader(_ doses: [(Date, Double)]) -> (Date, Date) -> Double? {
        { since, until in doses.filter { $0.0 > since && $0.0 <= until }.reduce(0) { $0 + $1.1 } }
    }

    // MARK: C1 : « Je ne mange pas » sur un repas annoncé non mangé

    func testCanCancelActiveOrAnnouncedNoRise() {
        let start = date(12)
        guard var e = started(takeOver(now: start)) else { return }
        XCTAssertTrue(AnnouncedMeal.canCancel(e, now: start.addingTimeInterval(10 * 60)))

        // Fin « aucune montée » à 13 h : annulable pendant 3 h.
        e.ended = date(13)
        e.endReason = .noRise
        XCTAssertTrue(AnnouncedMeal.canCancel(e, now: date(13, 5)))
        XCTAssertTrue(AnnouncedMeal.canCancel(e, now: date(15, 59)))
        XCTAssertFalse(AnnouncedMeal.canCancel(e, now: date(16)))

        // Autres fins : non.
        for reason: AutoMealDosing.EndReason in [.complete, .userBolus, .userStopped, .mealEntered, .refused, .remainderSent] {
            e.endReason = reason
            XCTAssertFalse(AnnouncedMeal.canCancel(e, now: date(13, 5)), "\(reason)")
        }
        // Fenêtre finie sans montée vue (fin par la nuit) : annulable ; avec montée vue : non.
        e.endReason = .windowOver
        e.riseSeen = false
        XCTAssertTrue(AnnouncedMeal.canCancel(e, now: date(13, 5)))
        e.riseSeen = true
        XCTAssertFalse(AnnouncedMeal.canCancel(e, now: date(13, 5)))

        // Repas automatique sans annonce terminé : non (comportement inchangé).
        var plain = AutoMealEpisode(moment: .lunch, mealTime: start, start: start, estimatedUnits: 6, baselineGlucose: 150)
        XCTAssertTrue(AnnouncedMeal.canCancel(plain, now: start))
        plain.ended = date(13)
        plain.endReason = .noRise
        XCTAssertFalse(AnnouncedMeal.canCancel(plain, now: date(13, 5)))
    }

    func testCancelledNoRiseMealIsNotResumable() {
        let start = date(12)
        guard var e = started(takeOver(now: start)) else { return }
        e.ended = date(13)
        e.endReason = .noRise
        XCTAssertTrue(AnnouncedMeal.isResumable(e))
        // « Je ne mange pas » après la fin : la raison devient l'arrêt par l'utilisateur.
        e.endReason = .userStopped
        XCTAssertFalse(AnnouncedMeal.isResumable(e))
        XCTAssertFalse(AnnouncedMeal.canCancel(e, now: date(13, 10)))
    }

    func testAnnouncedTextsAreShortAndWithoutEmDash() {
        let start = AnnouncedMeal.startNoticeText(sentFirst: 2, remaining: 6)
        XCTAssertTrue(start.contains("Je ne mange pas"))
        XCTAssertTrue(start.contains("2 U"))
        XCTAssertTrue(start.contains("6 U"))
        let nothingLeft = AnnouncedMeal.startNoticeText(sentFirst: 2, remaining: 0)
        XCTAssertFalse(nothingLeft.contains("0 U"))
        let noRise = AnnouncedMeal.noRiseText(sent: 2)
        XCTAssertTrue(noRise.contains("Je ne mange pas"))
        XCTAssertFalse(noRise.contains("Je vais manger"))
        for text in [start, nothingLeft, noRise, AnnouncedMeal.alreadyAnnouncedText, AnnouncedMeal.nightEndText,
                     AnnouncedMeal.unknownDoseText] {
            XCTAssertFalse(text.contains("—"), text)
        }
    }

    // MARK: I1 : rappel du repas habituel après une annonce

    func testRecentAnnouncementBlocksHabitualMeal() {
        let now = date(12, 30)
        func entry(_ at: Date, _ type: AnnouncedMealType = .usual, sentFirst: Double? = 2) -> AnnouncedMealEntry {
            AnnouncedMealEntry(date: at, type: type, carbs: 60, totalUnits: 10, proposedFirst: 2, sentFirst: sentFirst)
        }
        XCTAssertFalse(AnnouncedMeal.blocksHabitualMeal(entries: [], now: now))
        for type in AnnouncedMealType.allCases {
            XCTAssertTrue(AnnouncedMeal.blocksHabitualMeal(entries: [entry(date(12, 10), type)], now: now), "\(type)")
        }
        // Enregistrée avec une première dose de 0 : c'est une annonce.
        XCTAssertTrue(AnnouncedMeal.blocksHabitualMeal(entries: [entry(date(10, 31), sentFirst: 0)], now: now))
        // 3 h ou plus : plus de blocage.
        XCTAssertFalse(AnnouncedMeal.blocksHabitualMeal(entries: [entry(date(9, 30))], now: now))
        // Écran Bolus annulé (apéro noté sans dose) : rien n'a été donné, pas de blocage.
        XCTAssertFalse(AnnouncedMeal.blocksHabitualMeal(entries: [entry(date(12, 10), .apero, sentFirst: nil)], now: now))
        // Date dans le futur : dans le doute, bloqué.
        XCTAssertTrue(AnnouncedMeal.blocksHabitualMeal(entries: [entry(date(13))], now: now))
    }

    // MARK: I2 : bolus manuel après la reprise d'un repas en cours

    func testManualBolusDetectedAfterTakeover() {
        // Repas automatique : 3 U à 12 h 30 ; « Je mange » à 12 h 40 avec 2 U.
        var running = AutoMealEpisode(moment: .lunch, mealTime: date(12, 30), start: date(12, 30), estimatedUnits: 10,
                                      baselineGlucose: 150)
        running.sentUnits = 3
        running.parts = 1
        guard let e = started(takeOver(existing: running, sentFirst: 2, now: date(12, 40))) else { return }
        XCTAssertEqual(e.sentUnits, 5, accuracy: 1e-9)
        XCTAssertEqual(e.takenOverUnits ?? -1, 3, accuracy: 1e-9)
        // Bolus lus depuis le départ du nouvel épisode : 2 U (premier geste) → rien.
        XCTAssertFalse(AutoMealDosing.userBolused(given: 2, episode: e))
        XCTAssertFalse(AutoMealDosing.userBolused(given: 2.1, episode: e))
        // Bolus manuel de 3 U à 13 h : 5 U lus → détecté.
        XCTAssertTrue(AutoMealDosing.userBolused(given: 5, episode: e))
        // Après une partie de 1 U du nouvel épisode : 3 U lus, rien ; 3,2 U lus, détecté.
        var later = e
        later.sentUnits += 1
        XCTAssertFalse(AutoMealDosing.userBolused(given: 3, episode: later))
        XCTAssertTrue(AutoMealDosing.userBolused(given: 3.2, episode: later))
    }

    func testOldEpisodeWithoutTakenOverDecodes() throws {
        let start = date(12)
        let old = AutoMealEpisode(moment: .lunch, mealTime: start, start: start, estimatedUnits: 6, baselineGlucose: 150)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json.removeValue(forKey: "takenOverUnits")
        let read = try JSONDecoder().decode(AutoMealEpisode.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(read.takenOverUnits)
        // Sans reprise : règle d'avant (`given > sentUnits + 0,1`).
        var e = read
        e.sentUnits = 3
        XCTAssertFalse(AutoMealDosing.userBolused(given: 3.1, episode: e))
        XCTAssertTrue(AutoMealDosing.userBolused(given: 3.2, episode: e))
    }

    // MARK: I3 : bolus manuels faits juste avant l'annonce

    func testRecentManualBolusDeductedFromTotal() {
        // 6 U à la main à 12 h 00, « Je mange » à 12 h 05 d'un repas de 10 U, première dose 2 U.
        let announcedAt = date(12, 5)
        let doses = [(date(12), 6.0), (date(12, 6), 2.0)]
        let recent = AnnouncedMeal.recentUserBolus(existing: nil, announcedAt: announcedAt, now: date(12, 6),
                                                   read: reader(doses))
        XCTAssertEqual(recent ?? -1, 6, accuracy: 1e-9)
        guard let e = started(takeOver(sentFirst: 2, recentUserBolus: recent, now: date(12, 6))) else { return }
        // La suite ne dépasse pas 10 − 6 − 2 = 2 U.
        XCTAssertLessThanOrEqual(e.remainingUnits, 10 - 6 - 2 + 1e-9)
        XCTAssertEqual(e.remainingUnits, 2, accuracy: 1e-9)
        // Plus de 90 min avant l'annonce : pas déduit.
        XCTAssertEqual(AnnouncedMeal.recentUserBolus(existing: nil, announcedAt: announcedAt, now: date(12, 6),
                                                     read: reader([(date(10, 30), 6)])) ?? -1, 0, accuracy: 1e-9)
        // Bolus manuels plus gros que le repas : plus rien à envoyer, jamais négatif.
        guard let none = started(takeOver(sentFirst: 2, recentUserBolus: 12, now: date(12, 6))) else { return }
        XCTAssertEqual(none.remainingUnits, 0)
    }

    func testRecentManualBolusExcludesTakenOverParts() {
        // Repas automatique parti à 11 h 30 : 3 U (11 h 30 et 11 h 45). Bolus manuel de 6 U à 11 h 00, puis 1 U à 11 h 50.
        var running = AutoMealEpisode(moment: .lunch, mealTime: date(11, 30), start: date(11, 30), estimatedUnits: 10,
                                      baselineGlucose: 150)
        running.sentUnits = 3
        running.parts = 2
        let announcedAt = date(12, 5)
        let doses = [(date(11), 6.0), (date(11, 30), 1.5), (date(11, 45), 1.5), (date(11, 50), 1.0), (date(12, 6), 2.0)]
        let recent = AnnouncedMeal.recentUserBolus(existing: running, announcedAt: announcedAt, now: date(12, 6),
                                                   read: reader(doses))
        XCTAssertEqual(recent ?? -1, 7, accuracy: 1e-9)
        guard let e = started(takeOver(existing: running, plan: plan(total: 12), sentFirst: 2, recentUserBolus: recent,
                                       now: date(12, 6))) else { return }
        // 12 − 7 (manuels) − 3 (repas automatique) − 2 (premier geste) = 0.
        XCTAssertEqual(e.remainingUnits, 0, accuracy: 1e-9)
        // Lecture impossible : pas de suite (dans le doute).
        XCTAssertNil(AnnouncedMeal.recentUserBolus(existing: nil, announcedAt: announcedAt, now: date(12, 6),
                                                   read: { _, _ in nil }))
        XCTAssertTrue(isNothing(takeOver(recentUserBolus: nil, now: date(12, 6))))
        XCTAssertTrue(isNothing(takeOver(recentUserBolus: .nan, now: date(12, 6))))
    }

    // MARK: I4 : épisode qui déborde sur la nuit

    func testEpisodeEndsAtNight() {
        let start = date(23, 30)
        guard var e = started(takeOver(type: .restaurant, now: start)) else { return }
        e.lastSend = nil
        let rising = series(from: date(23, 40), values: [150, 160, 170, 180])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: date(23, 55), timeZone: paris), .send(5))
        let risingLate = series(from: date(23, 45), values: [160, 170, 180, 190])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: risingLate, now: date(0, 0, day: 6), timeZone: paris), .end(.windowOver))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: [], now: date(0, 30, day: 6), timeZone: paris), .end(.windowOver))
    }

    // MARK: M1 : première dose inconnue (données de la pompe anciennes)

    func testUnknownFirstDoseStartsNothing() {
        XCTAssertTrue(isNothing(takeOver(sentFirst: 0, firstDoseKnown: false, now: date(12))))
        XCTAssertNotNil(started(takeOver(sentFirst: 0, firstDoseKnown: true, now: date(12))))
    }

    // MARK: M2 : aucune partie automatique pendant « Je mange »

    func testAnnouncementInProgressSuspendsAutoSend() {
        let now = date(12)
        XCTAssertFalse(AnnouncedMeal.suspendsAutoSend(announcingSince: nil, now: now))
        XCTAssertTrue(AnnouncedMeal.suspendsAutoSend(announcingSince: now.addingTimeInterval(-5 * 60), now: now))
        XCTAssertTrue(AnnouncedMeal.suspendsAutoSend(announcingSince: now.addingTimeInterval(-29 * 60), now: now))
        // Écran oublié : la suspension tombe après 30 min.
        XCTAssertFalse(AnnouncedMeal.suspendsAutoSend(announcingSince: now.addingTimeInterval(-30 * 60), now: now))
        // Date dans le futur : dans le doute, suspendu.
        XCTAssertTrue(AnnouncedMeal.suspendsAutoSend(announcingSince: now.addingTimeInterval(60), now: now))
    }

    // MARK: M4 : effet réel du grignotage dans les réglages

    func testFirstShareOfUsualMeal() {
        let s = AnnouncedMealSettings.default
        XCTAssertEqual(s.firstShareOfUsualMeal(.snack) ?? -1, 0.15, accuracy: 1e-9)
        XCTAssertEqual(s.firstShareOfUsualMeal(.usual) ?? -1, 0.6, accuracy: 1e-9)
        XCTAssertEqual(s.firstShareOfUsualMeal(.restaurant) ?? -1, 0.65, accuracy: 1e-9)
        XCTAssertNil(s.firstShareOfUsualMeal(.apero))
        XCTAssertNil(s.firstShareOfUsualMeal(.gouter))
    }
}
