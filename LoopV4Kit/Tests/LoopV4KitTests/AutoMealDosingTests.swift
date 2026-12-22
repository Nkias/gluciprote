import XCTest
@testable import LoopV4Kit

final class AutoMealDosingTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: hour, minute: minute))!
    }

    private func series(from start: Date, values: [Double], every minutes: Double = 5) -> [GlucosePoint] {
        values.enumerated().map { GlucosePoint(date: start.addingTimeInterval(Double($0.offset) * minutes * 60), mgdl: $0.element) }
    }

    private func episode(start: Date, estimate: Double = 10, baseline: Double = 150) -> AutoMealEpisode {
        AutoMealEpisode(moment: .lunch, mealTime: start.addingTimeInterval(20 * 60), start: start,
                        estimatedUnits: estimate, baselineGlucose: baseline)
    }

    // MARK: Départ

    func testCanStartOnlyClosedPilotedDaytime() {
        let noon = date(12)
        XCTAssertTrue(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                              recentBolusUnits: 0, lastMeal: nil))
        XCTAssertTrue(AutoMealDosing.canStart(mode: .semiClosed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                              recentBolusUnits: 0, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .open, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: false, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: date(5, 50), timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: nil))
    }

    func testNoStartAfterRecentBolusOrMeal() {
        let noon = date(12)
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 2, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: nil, lastMeal: nil))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                               recentBolusUnits: 0, lastMeal: date(11)))
        XCTAssertTrue(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 10,
                                              recentBolusUnits: 1.9, lastMeal: date(10)))
        XCTAssertFalse(AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: noon, timeZone: paris, estimate: 0,
                                               recentBolusUnits: 0, lastMeal: nil))
    }

    // MARK: 1re partie

    func testFirstPartIsFortyPercentWhenGlucoseAllows() {
        // 300 mg/dL, sensibilité 20 : marge (300 − 100) ÷ 20 = 10 U ; 40 % de 10 U = 4 U.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 300, sensitivity: 20, insulinOnBoard: 0), 4, accuracy: 1e-9)
    }

    func testFirstPartNeverTakesGlucoseUnderFloor() {
        // 183, insuline active 2,1 : (183 − 100) ÷ 20 − 2,1 = 2,05 U.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 183, sensitivity: 20, insulinOnBoard: 2.1), 2.05, accuracy: 1e-9)
        // 120 : 1 U au plus.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 120, sensitivity: 20, insulinOnBoard: 0), 1, accuracy: 1e-9)
        // Sous 100, ou insuline active qui mange la marge : rien.
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 95, sensitivity: 20, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 140, sensitivity: 20, insulinOnBoard: 3), 0)
    }

    func testFirstPartCappedAndSafeOnBadData() {
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 20, glucose: 400, sensitivity: 20, insulinOnBoard: 0), 5, accuracy: 1e-9)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: nil, sensitivity: 20, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: .nan, sensitivity: 20, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 300, sensitivity: 0, insulinOnBoard: 0), 0)
        XCTAssertEqual(AutoMealDosing.firstPart(estimate: 10, glucose: 300, sensitivity: 20, insulinOnBoard: .nan), 0)
    }

    // MARK: Montée et suite

    func testWaitsWithoutRiseThenStopsAfterOneHour() {
        let start = date(12)
        let flat = series(from: start, values: Array(repeating: 150, count: 13))
        var e = episode(start: start)
        e.sentUnits = 4
        e.lastSend = start
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(30 * 60)), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(60 * 60)), .end(.noRise))
    }

    func testSendsRestWhenRiseDetectedInStepsOfFive() {
        let start = date(12)
        var e = episode(start: start, estimate: 13)
        e.sentUnits = 2
        e.lastSend = start
        let rising = series(from: start, values: [150, 150, 152, 158, 166])   // +16 en 20 min
        let now = start.addingTimeInterval(20 * 60)
        XCTAssertTrue(AutoMealDosing.isRising(baseline: 150, glucose: rising, now: now))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: now), .send(5))
        // 10 min après un envoi : on attend 15 min.
        e.sentUnits = 7
        e.lastSend = now
        e.riseSeen = true
        let later = series(from: start, values: [150, 150, 152, 158, 166, 175, 184])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: later, now: now.addingTimeInterval(10 * 60)), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: later + [GlucosePoint(date: now.addingTimeInterval(15 * 60), mgdl: 190)],
                                           now: now.addingTimeInterval(15 * 60)), .send(5))
    }

    func testNeverExceedsEstimate() {
        let start = date(12)
        var e = episode(start: start, estimate: 10)
        e.sentUnits = 8.5
        e.lastSend = start
        e.riseSeen = true
        let rising = series(from: start, values: [150, 160, 170, 180, 190, 200])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: start.addingTimeInterval(25 * 60)), .send(1.5))
        e.sentUnits = 10
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: start.addingTimeInterval(45 * 60)), .end(.complete))
    }

    func testRiseNeedsFreshGlucose() {
        let start = date(12)
        let old = series(from: start, values: [150, 170])
        XCTAssertFalse(AutoMealDosing.isRising(baseline: 150, glucose: old, now: start.addingTimeInterval(40 * 60)))
    }

    func testAfterRiseSeenNoNoRiseStopButWindowEnds() {
        let start = date(12)
        var e = episode(start: start)
        e.sentUnits = 4
        e.riseSeen = true
        let flat = series(from: start, values: Array(repeating: 150, count: 25))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(90 * 60)), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: start.addingTimeInterval(120 * 60)), .end(.windowOver))
    }

    // MARK: Épisode annoncé (« Je mange », 05/12/2026)

    private func announced(_ type: AnnouncedMealType, start: Date) -> AutoMealEpisode {
        var e = episode(start: start, estimate: 10)
        e.sentUnits = 4
        e.parts = 1
        e.lastSend = start.addingTimeInterval(60 * 60)
        e.riseSeen = true
        e.announcedType = type
        e.window = type.hasSecondWave ? AnnouncedMeal.secondWaveWindow : nil
        return e
    }

    func testAnnouncedEpisodeDecodesOldFile() throws {
        // Fichier écrit avant « Je mange » : aucun des nouveaux champs.
        let old = episode(start: date(12))
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json.removeValue(forKey: "announcedType")
        json.removeValue(forKey: "carbEntryID")
        json.removeValue(forKey: "window")
        XCTAssertNotNil(json["estimatedUnits"])
        let read = try JSONDecoder().decode(AutoMealEpisode.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(read.announcedType)
        XCTAssertNil(read.carbEntryID)
        XCTAssertNil(read.window)
        XCTAssertEqual(read, old)
        // Et les nouveaux champs survivent à l'aller-retour.
        var new = old
        new.announcedType = .restaurant
        new.carbEntryID = UUID()
        new.window = AnnouncedMeal.secondWaveWindow
        XCTAssertEqual(try JSONDecoder().decode(AutoMealEpisode.self, from: JSONEncoder().encode(new)), new)
    }

    func testRestaurantWindowIsThreeHours() {
        let start = date(12)
        let e = announced(.restaurant, start: start)
        // 2 h 15 à 2 h 30 : 190 → 208, pente +1,2 mg/dL/min.
        let high = series(from: start.addingTimeInterval(135 * 60), values: [190, 196, 202, 208])
        let now = start.addingTimeInterval(150 * 60)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: high, now: now), .send(5))
        // Même repas sans annonce : fenêtre de 2 h.
        var plain = e
        plain.announcedType = nil
        plain.window = nil
        XCTAssertEqual(AutoMealDosing.next(plain, glucose: high, now: now), .end(.windowOver))
        // 3 h : fin, même en montée.
        let later = series(from: start.addingTimeInterval(165 * 60), values: [220, 226, 232, 238])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: later, now: start.addingTimeInterval(180 * 60)), .end(.windowOver))
    }

    func testSecondWaveNeedsHighAndRising() {
        let start = date(12)
        let e = announced(.fastFood, start: start)
        let now = start.addingTimeInterval(135 * 60)
        let from = start.addingTimeInterval(120 * 60)
        // 170, pente +1 : monte (+20 depuis le départ) mais sous 180 → on attend.
        XCTAssertEqual(AutoMealDosing.next(e, glucose: series(from: from, values: [155, 160, 165, 170]), now: now), .wait)
        // 190, pente +0,6 → envoi.
        XCTAssertEqual(AutoMealDosing.next(e, glucose: series(from: from, values: [181, 184, 187, 190]), now: now), .send(5))
        // 190, pente +0,4 → on attend.
        XCTAssertEqual(AutoMealDosing.next(e, glucose: series(from: from, values: [184, 186, 188, 190]), now: now), .wait)
        // 190 et pente +0,6, mais mesure trop vieille → on attend.
        XCTAssertEqual(AutoMealDosing.next(e, glucose: series(from: from.addingTimeInterval(-20 * 60), values: [181, 184, 187, 190]),
                                           now: now), .wait)
        // Avant 2 h : règle habituelle de la montée (+16 depuis le départ).
        let early = start.addingTimeInterval(80 * 60)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: series(from: early.addingTimeInterval(-15 * 60), values: [150, 155, 160, 166]),
                                           now: early), .send(5))
    }

    func testUsualAnnouncedEpisodeKeepsTwoHourWindow() {
        let start = date(12)
        let e = announced(.usual, start: start)
        XCTAssertNil(e.window)
        let high = series(from: start.addingTimeInterval(105 * 60), values: [190, 196, 202, 208])
        XCTAssertEqual(AutoMealDosing.next(e, glucose: high, now: start.addingTimeInterval(120 * 60)), .end(.windowOver))
        XCTAssertEqual(AutoMealDosing.next(announced(.apero, start: start), glucose: high, now: start.addingTimeInterval(120 * 60)),
                       .end(.windowOver))
    }

    // MARK: Réouverture pour la saisie

    /// « Je mange » repas habituel dont toute la dose est partie d'un coup, clos « dose complète ».
    private func completedAnnounced(start: Date) -> AutoMealEpisode {
        var e = episode(start: start, estimate: 5.15)
        e.sentUnits = 5.15
        e.parts = 1
        e.announcedType = .usual
        e.carbEntryID = UUID()
        e.ended = start.addingTimeInterval(30)
        e.endReason = .complete
        return e
    }

    func testCompletedAnnouncedMealReopensForEntryWithinThreeHours() {
        let start = date(12)
        let e = completedAnnounced(start: start)
        XCTAssertTrue(AutoMealDosing.reopensForEntry(e, now: start.addingTimeInterval(19 * 60), timeZone: paris))
        XCTAssertTrue(AutoMealDosing.reopensForEntry(e, now: start.addingTimeInterval(2 * 3600 + 59 * 60), timeZone: paris))
        XCTAssertFalse(AutoMealDosing.reopensForEntry(e, now: start.addingTimeInterval(3 * 3600), timeZone: paris))
        XCTAssertFalse(AutoMealDosing.reopensForEntry(e, now: start.addingTimeInterval(-60), timeZone: paris))
    }

    func testReopenRefusedOutsideItsCase() {
        let start = date(12)
        let now = start.addingTimeInterval(20 * 60)
        var other = completedAnnounced(start: start)
        other.endReason = .userStopped
        XCTAssertFalse(AutoMealDosing.reopensForEntry(other, now: now, timeZone: paris))
        var automatic = completedAnnounced(start: start)
        automatic.announcedType = nil
        XCTAssertFalse(AutoMealDosing.reopensForEntry(automatic, now: now, timeZone: paris))
        var noEstimate = completedAnnounced(start: start)
        noEstimate.carbEntryID = nil
        XCTAssertFalse(AutoMealDosing.reopensForEntry(noEstimate, now: now, timeZone: paris))
        var alreadyTaken = completedAnnounced(start: start)
        alreadyTaken.enteredCarbIDs = [UUID()]
        XCTAssertFalse(AutoMealDosing.reopensForEntry(alreadyTaken, now: now, timeZone: paris))
        var offMeal = completedAnnounced(start: start)
        offMeal.offMeal = true
        XCTAssertFalse(AutoMealDosing.reopensForEntry(offMeal, now: now, timeZone: paris))
        var active = completedAnnounced(start: start)
        active.ended = nil
        active.endReason = nil
        XCTAssertFalse(AutoMealDosing.reopensForEntry(active, now: now, timeZone: paris))
        // La nuit aussi (décision de conception) : une saisie est une décision de l'utilisateur.
        var night = completedAnnounced(start: date(0, 10))
        XCTAssertTrue(AutoMealDosing.reopensForEntry(night, now: date(0, 30), timeZone: paris))
        // Repas coupé par la nuit : repris. Fenêtre de 2 h écoulée en plein jour : inchangé, non.
        night.endReason = .windowOver
        night.ended = date(0, 10)
        XCTAssertTrue(AutoMealDosing.reopensForEntry(night, now: date(0, 30), timeZone: paris))
        night.ended = date(12)
        XCTAssertFalse(AutoMealDosing.reopensForEntry(night, now: date(0, 30), timeZone: paris))
        // Rouvert la nuit avec un reste : il attend la saisie, aucune part ne part ; ensuite il se clôt.
        night.ended = date(0, 10)
        night.estimatedUnits = night.sentUnits + 3
        let reopened = AutoMealDosing.reopenedForEntry(night, now: date(0, 30))
        XCTAssertEqual(AutoMealDosing.next(reopened, glucose: [], now: date(0, 31), timeZone: paris), .wait)
        XCTAssertEqual(AutoMealDosing.next(reopened, glucose: [], now: date(0, 36), timeZone: paris), .end(.windowOver))
    }

    func testReopenedEpisodeWaitsForEntryThenClosesSilently() {
        let start = date(6, 32)
        let reopenedAt = date(6, 51)
        let e = AutoMealDosing.reopenedForEntry(completedAnnounced(start: start), now: reopenedAt)
        XCTAssertTrue(e.isActive)
        XCTAssertNil(e.endReason)
        XCTAssertEqual(e.sentUnits, 5.15)
        XCTAssertEqual(e.reopenedForEntryAt, reopenedAt)
        let flat = series(from: start, values: Array(repeating: 120, count: 10))
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: reopenedAt.addingTimeInterval(60), timeZone: paris), .wait)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: reopenedAt.addingTimeInterval(5 * 60), timeZone: paris),
                       .end(.complete))
        XCTAssertTrue(AutoMealDosing.closesSilentlyAfterReopen(e))
        // Saisie reprise : plus d'attente, plus de clôture silencieuse.
        var taken = e
        taken.enteredCarbIDs = [UUID()]
        XCTAssertFalse(AutoMealDosing.isHoldingForEntry(taken, now: reopenedAt.addingTimeInterval(60)))
        XCTAssertFalse(AutoMealDosing.closesSilentlyAfterReopen(taken))
        // Jamais rouvert : comportement inchangé.
        var plain = completedAnnounced(start: start)
        plain.ended = nil
        plain.endReason = nil
        XCTAssertEqual(AutoMealDosing.next(plain, glucose: flat, now: start.addingTimeInterval(60), timeZone: paris), .end(.complete))
        XCTAssertFalse(AutoMealDosing.closesSilentlyAfterReopen(plain))
    }

    func testReopenedFieldSurvivesCodable() throws {
        let e = AutoMealDosing.reopenedForEntry(completedAnnounced(start: date(12)), now: date(12, 20))
        let read = try JSONDecoder().decode(AutoMealEpisode.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(read, e)
    }
}

/// Reprise du repas automatique par « Je mange » (05/12/2026).
final class AnnouncedTakeoverTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: hour, minute: minute))!
    }

    private func plan(_ type: AnnouncedMealType = .usual, total: Double = 6, first: Double = 3.6) -> AnnouncedMealPlan {
        AnnouncedMealPlan(type: type, moment: .lunch, carbs: 60, totalUnits: total, firstUnits: first, reason: "")
    }

    private func takeOver(existing: AutoMealEpisode? = nil, type: AnnouncedMealType = .usual, plan: AnnouncedMealPlan? = nil,
                          sentFirst: Double = 3.6, carbsSaved: Bool = true, glucose: Double? = 150, mode: LoopMode = .closed, pumpPiloted: Bool = true,
                          senderReady: Bool = true, carbEntryID: UUID? = nil, now: Date? = nil) -> AnnouncedTakeover {
        AnnouncedMeal.takeOver(existing: existing, type: type, plan: plan ?? self.plan(type), sentFirst: sentFirst,
                               carbsSaved: carbsSaved, firstDoseKnown: true, recentUserBolus: 0, glucose: glucose, mode: mode, pumpPiloted: pumpPiloted, senderReady: senderReady,
                               carbEntryID: carbEntryID, now: now ?? date(12), timeZone: paris)
    }

    private func started(_ result: AnnouncedTakeover, file: StaticString = #filePath,
                         line: UInt = #line) -> (episode: AutoMealEpisode, closedExisting: Bool)? {
        guard case .start(let episode, let closedExisting) = result else {
            XCTFail("aucun épisode : \(result)", file: file, line: line)
            return nil
        }
        return (episode, closedExisting)
    }

    private func isNothing(_ result: AnnouncedTakeover) -> Bool {
        if case .nothing = result { return true }
        return false
    }

    /// Décision de conception : toute la dose prévue injectée à l'écran Bolus (ou plus) : aucun complément.
    func testFullDoseAtScreenLeavesNothingToSend() {
        let now = date(12)
        // Recommandation de Loop affichée (8,35 U) plus basse que le total estimé (9 U) : c'est elle, la dose prévue.
        var withReco = plan(total: 9, first: 1.5)
        withReco.loopRecommendation = 8.35
        for injected in [8.35, 8.5, 10] {
            guard let (e, _) = started(takeOver(plan: withReco, sentFirst: injected, now: now)) else { return }
            XCTAssertEqual(e.remainingUnits, 0, "\(injected) U injectés : rien à compléter")
            XCTAssertEqual(AutoMealDosing.next(e, glucose: [GlucosePoint(date: now, mgdl: 150)], now: now.addingTimeInterval(60)),
                           .end(.complete))
        }
        // Moins que la dose prévue : le complément reste, borné par la recommandation.
        guard let (part, _) = started(takeOver(plan: withReco, sentFirst: 1.5, now: now)) else { return }
        XCTAssertEqual(part.remainingUnits, 8.35 - 1.5, accuracy: 1e-9)
        // Recommandation nulle ou absente : le total estimé seul compte (comportement d'avant).
        var zeroReco = plan(total: 6, first: 0)
        zeroReco.loopRecommendation = 0
        XCTAssertEqual(started(takeOver(plan: zeroReco, sentFirst: 2, now: now))?.episode.remainingUnits ?? -1, 4, accuracy: 1e-9)
        XCTAssertEqual(started(takeOver(sentFirst: 6, now: now))?.episode.remainingUnits, 0)
        // Recommandation plus haute que le total : le total reste le plafond.
        var highReco = plan(total: 6, first: 3.6)
        highReco.loopRecommendation = 9
        XCTAssertEqual(started(takeOver(plan: highReco, sentFirst: 3.6, now: now))?.episode.remainingUnits ?? -1, 2.4, accuracy: 1e-9)
    }

    /// Décision de conception : ce que l'injection couvre déjà des glucides, dit dans la notification de départ.
    func testCoveredCarbs() {
        // 8,5 U pour 8,35 U prévus : les 51 g sont couverts (jamais plus que le repas).
        XCTAssertEqual(AnnouncedMeal.coveredCarbs(carbs: 51, sent: 8.5, planned: 8.35), 51, accuracy: 1e-9)
        XCTAssertEqual(AnnouncedMeal.coveredCarbs(carbs: 51, sent: 8.35, planned: 8.35), 51, accuracy: 1e-9)
        // 1,5 U sur 8,35 U : environ 9 g.
        XCTAssertEqual(AnnouncedMeal.coveredCarbs(carbs: 51, sent: 1.5, planned: 8.35), 51 * 1.5 / 8.35, accuracy: 1e-9)
        XCTAssertEqual(AnnouncedMeal.coveredCarbs(carbs: 51, sent: 0, planned: 8.35), 0)
        // Dose prévue nulle ou illisible : rien n'est dit couvert (dans le doute).
        XCTAssertEqual(AnnouncedMeal.coveredCarbs(carbs: 51, sent: 2, planned: 0), 0)
        XCTAssertEqual(AnnouncedMeal.coveredCarbs(carbs: 51, sent: .nan, planned: 8), 0)

        let full = AnnouncedMeal.startNoticeText(sentFirst: 8.5, remaining: 0, carbs: 51, covered: 51)
        XCTAssertTrue(full.contains("8,5 U couvrent les 51 g du repas"), full)
        XCTAssertTrue(full.contains("Rien de plus ne sera envoyé"))
        let part = AnnouncedMeal.startNoticeText(sentFirst: 1.5, remaining: 6.85, carbs: 51, covered: 9.16)
        XCTAssertTrue(part.contains("1,5 U couvrent ≈ 9 g sur 51 g"), part)
        XCTAssertTrue(part.contains("6,85 U"))
        XCTAssertFalse(full.contains("—") || part.contains("—"))
    }

    func testFirstDoseDoesNotEndAsUserBolus() {
        let now = date(12)
        let id = UUID()
        guard let (e, closed) = started(takeOver(carbEntryID: id, now: now)) else { return }
        XCTAssertFalse(closed)
        XCTAssertEqual(e.sentUnits, 3.6, accuracy: 1e-9)
        XCTAssertEqual(e.estimatedUnits, 6)
        XCTAssertEqual(e.parts, 1)
        XCTAssertEqual(e.start, now)
        XCTAssertEqual(e.lastSend, now)
        XCTAssertEqual(e.baselineGlucose, 150)
        XCTAssertEqual(e.moment, .lunch)
        XCTAssertEqual(e.announcedType, .usual)
        XCTAssertEqual(e.carbEntryID, id)
        XCTAssertNil(e.window)
        XCTAssertTrue(e.isActive)
        // Le lecteur de Loop renvoie le bolus de l'écran Bolus (3,6 U depuis départ − 60 s) : pas « bolus de l'utilisateur ».
        XCTAssertFalse(AutoMealDosing.userBolused(given: 3.6, episode: e))
        XCTAssertTrue(AutoMealDosing.userBolused(given: 3.8, episode: e))
        // Montée juste après le premier geste : la suite attend 15 min.
        let rising = [GlucosePoint(date: now, mgdl: 150), GlucosePoint(date: now.addingTimeInterval(5 * 60), mgdl: 170)]
        XCTAssertEqual(AutoMealDosing.next(e, glucose: rising, now: now.addingTimeInterval(5 * 60)), .wait)
    }

    func testRunningAutoMealIsTakenOver() {
        let now = date(12)
        var running = AutoMealEpisode(moment: .lunch, mealTime: date(12, 15), start: date(11, 45), estimatedUnits: 7,
                                      baselineGlucose: 140)
        running.sentUnits = 2
        running.parts = 1
        guard let (e, closed) = started(takeOver(existing: running, plan: plan(total: 6, first: 3), sentFirst: 3, now: now))
        else { return }
        XCTAssertTrue(closed)
        XCTAssertNotEqual(e.id, running.id)
        XCTAssertEqual(e.sentUnits, 5, accuracy: 1e-9)
        XCTAssertEqual(e.remainingUnits, 1, accuracy: 1e-9)
        XCTAssertEqual(e.estimatedUnits, 6)
        // Le lecteur compte 3 U (premier geste) : rien.
        XCTAssertFalse(AutoMealDosing.userBolused(given: 3, episode: e))
        // Relecture finale (I2) : les 2 U repris sont partis avant le départ, ils ne sont plus comptés comme lus. 5 U lus
        // = un bolus en plus, arrêt (une partie automatique de la toute dernière minute avant le départ donnerait le même
        // arrêt : sens prudent, et « Je mange » retient les parties automatiques pendant l'annonce).
        XCTAssertEqual(e.takenOverUnits, 2)
        XCTAssertTrue(AutoMealDosing.userBolused(given: 5, episode: e))
    }

    func testAutoMealEndedByTheFirstDoseIsStillDeducted() {
        // La boucle a pu clore le repas automatique pendant l'écran Bolus (bolus ou glucides vus) : déjà envoyé déduit.
        let now = date(12)
        var ended = AutoMealEpisode(moment: .lunch, mealTime: date(12, 15), start: date(11, 45), estimatedUnits: 7,
                                    baselineGlucose: 140)
        ended.sentUnits = 2
        ended.ended = now.addingTimeInterval(-2 * 60)
        ended.endReason = .userBolus
        guard let (e, closed) = started(takeOver(existing: ended, plan: plan(total: 6, first: 3), sentFirst: 3, now: now))
        else { return }
        XCTAssertFalse(closed)
        XCTAssertEqual(e.sentUnits, 5, accuracy: 1e-9)
        // Terminé depuis plus de 15 min : un autre repas, rien n'est déduit.
        ended.ended = now.addingTimeInterval(-60 * 60)
        guard let (other, _) = started(takeOver(existing: ended, plan: plan(total: 6, first: 3), sentFirst: 3, now: now))
        else { return }
        XCTAssertEqual(other.sentUnits, 3, accuracy: 1e-9)
        // Fin datée dans le futur (horloge douteuse) : dans le doute, déduit.
        ended.ended = now.addingTimeInterval(10 * 60)
        XCTAssertEqual(started(takeOver(existing: ended, plan: plan(total: 6, first: 3), sentFirst: 3, now: now))?.episode.sentUnits, 5)
        // Repas en cours illisible : aucune suite.
        var corrupt = ended
        corrupt.ended = nil
        corrupt.sentUnits = .nan
        XCTAssertTrue(isNothing(takeOver(existing: corrupt, now: now)))
    }

    func testCancelledBolusStartsNothing() {
        // Écran Bolus annulé : rien d'enregistré, aucune suite, quelle que soit la dose.
        XCTAssertTrue(isNothing(takeOver(sentFirst: 0, carbsSaved: false)))
        XCTAssertTrue(isNothing(takeOver(sentFirst: 3.6, carbsSaved: false)))
        // Dose illisible : rien.
        XCTAssertTrue(isNothing(takeOver(sentFirst: -1)))
        XCTAssertTrue(isNothing(takeOver(sentFirst: .nan)))
        XCTAssertTrue(isNothing(takeOver(sentFirst: .infinity)))
    }

    /// Spec 5.2 / 6.1 : glucides enregistrés avec une première dose de 0 (retenue par le plancher) : la suite démarre,
    /// tout le total reste à envoyer à la montée, sans attente de 15 min.
    func testSavedWithZeroFirstDoseStartsEpisode() {
        let now = date(12)
        let id = UUID()
        guard let (e, closed) = started(takeOver(sentFirst: 0, carbEntryID: id, now: now)) else { return }
        XCTAssertFalse(closed)
        XCTAssertEqual(e.sentUnits, 0)
        XCTAssertEqual(e.parts, 0)
        XCTAssertNil(e.lastSend)
        XCTAssertEqual(e.remainingUnits, 6, accuracy: 1e-9)
        XCTAssertEqual(e.carbEntryID, id)
        XCTAssertTrue(e.isActive)
        // Pas de montée : on attend (pas de fin immédiate).
        let flat = [GlucosePoint(date: now, mgdl: 150), GlucosePoint(date: now.addingTimeInterval(5 * 60), mgdl: 150)]
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: now.addingTimeInterval(5 * 60)), .wait)
        // Montée confirmée : la première partie part tout de suite.
        let rising = [GlucosePoint(date: now, mgdl: 150), GlucosePoint(date: now.addingTimeInterval(5 * 60), mgdl: 170)]
        guard case .send(let units) = AutoMealDosing.next(e, glucose: rising, now: now.addingTimeInterval(5 * 60)) else {
            return XCTFail("la suite devrait partir à la montée")
        }
        XCTAssertGreaterThan(units, 0)
        // Un repas automatique en cours est déduit, rien d'autre.
        var running = AutoMealEpisode(moment: .lunch, mealTime: date(11, 50), start: date(11, 45), estimatedUnits: 7,
                                      baselineGlucose: 140)
        running.sentUnits = 2
        running.parts = 1
        running.lastSend = date(11, 55)
        guard let (r, closedRunning) = started(takeOver(existing: running, sentFirst: 0, now: now)) else { return }
        XCTAssertTrue(closedRunning)
        XCTAssertEqual(r.sentUnits, 2, accuracy: 1e-9)
        XCTAssertEqual(r.remainingUnits, 4, accuracy: 1e-9)
        // Saisie la nuit : avis, comme avec une dose.
        XCTAssertNotNil(keptAtNight(takeOver(sentFirst: 0, now: date(2))))
    }

    private func keptAtNight(_ decision: AnnouncedTakeover) -> AutoMealEpisode? {
        if case .nightNotice(let episode) = decision { return episode }
        return nil
    }

    func testNightSendsNothingButKeepsTheMealForAnEntry() {
        for now in [date(2), date(5, 59)] {
            let kept = keptAtNight(takeOver(now: now))
            XCTAssertEqual(kept?.isActive, false)   // clos : aucune suite automatique
            XCTAssertEqual(kept?.endReason, .windowOver)
            XCTAssertNotNil(kept?.announcedType)
        }
        // Écran annulé la nuit : rien, pas même l'avis.
        XCTAssertTrue(isNothing(takeOver(sentFirst: 0, carbsSaved: false, now: date(2))))
        XCTAssertNotNil(started(takeOver(now: date(6))))
    }

    func testAperoStartsEpisode() {
        guard let (e, _) = started(takeOver(type: .apero, plan: plan(.apero, total: 1, first: 1), sentFirst: 1)) else { return }
        XCTAssertEqual(e.announcedType, .apero)
        XCTAssertNil(e.window)
        XCTAssertEqual(e.remainingUnits, 0)
        guard let (g, _) = started(takeOver(type: .gouter, plan: plan(.gouter, total: 1.6, first: 1.6), sentFirst: 1.6)) else { return }
        XCTAssertEqual(g.announcedType, .gouter)
    }

    func testSecondWaveTypesGetThreeHourWindow() {
        XCTAssertEqual(started(takeOver(type: .restaurant))?.episode.window, AnnouncedMeal.secondWaveWindow)
        XCTAssertEqual(started(takeOver(type: .fastFood))?.episode.window, AnnouncedMeal.secondWaveWindow)
        XCTAssertNil(started(takeOver(type: .snack))?.episode.window)
    }

    func testOnlyWhenLoopCanSendTheRest() {
        XCTAssertTrue(isNothing(takeOver(mode: .open)))
        XCTAssertTrue(isNothing(takeOver(pumpPiloted: false)))
        XCTAssertTrue(isNothing(takeOver(glucose: nil)))
        XCTAssertTrue(isNothing(takeOver(glucose: .nan)))
        XCTAssertTrue(isNothing(takeOver(plan: plan(total: 0, first: 0))))
        // Fermée sans moyen d'envoi : rien ; semi-fermée : chaque partie est proposée, donc possible.
        XCTAssertTrue(isNothing(takeOver(senderReady: false)))
        XCTAssertNotNil(started(takeOver(mode: .semiClosed, senderReady: false)))
        // Ouverte la nuit : rien, sans avis (aucune suite n'était possible de toute façon).
        XCTAssertTrue(isNothing(takeOver(mode: .open, now: date(2))))
    }

    func testTotalCappedByBolusCeiling() {
        guard let (e, _) = started(takeOver(plan: plan(total: 40, first: 5), sentFirst: 5)) else { return }
        XCTAssertEqual(e.estimatedUnits, BolusCeiling.limit)
    }

    func testAnnouncedMealIgnoredOnlyUpToOneMinuteAfterStart() {
        let start = date(12)
        guard let (e, _) = started(takeOver(now: start)) else { return }
        XCTAssertTrue(AnnouncedMeal.ignoresMeal(start.addingTimeInterval(-5 * 60), episode: e))
        XCTAssertTrue(AnnouncedMeal.ignoresMeal(start.addingTimeInterval(60), episode: e))
        XCTAssertFalse(AnnouncedMeal.ignoresMeal(start.addingTimeInterval(61), episode: e))
        // Repas automatique sans annonce : aucun repas ignoré.
        let plain = AutoMealEpisode(moment: .lunch, mealTime: start, start: start, estimatedUnits: 6, baselineGlucose: 150)
        XCTAssertFalse(AnnouncedMeal.ignoresMeal(start.addingTimeInterval(-5 * 60), episode: plain))
    }

    func testAnnouncedMealStoppedIsNotResumable() {
        let start = date(12)
        guard var (e, _) = started(takeOver(type: .restaurant, carbEntryID: UUID(), now: start)) else { return }
        XCTAssertTrue(AnnouncedMeal.isResumable(e))
        // « Je ne mange pas / plus tard » : ni « Je vais manger » ni « Envoyer le reste ».
        e.ended = start.addingTimeInterval(20 * 60)
        e.endReason = .userStopped
        XCTAssertFalse(AnnouncedMeal.isResumable(e))
        // Autres fins d'un repas annoncé : inchangé.
        e.endReason = .noRise
        XCTAssertTrue(AnnouncedMeal.isResumable(e))
        // Repas automatique sans annonce : inchangé, même arrêté par l'utilisateur.
        var plain = AutoMealEpisode(moment: .lunch, mealTime: start, start: start, estimatedUnits: 6, baselineGlucose: 150)
        plain.ended = start.addingTimeInterval(20 * 60)
        plain.endReason = .userStopped
        XCTAssertTrue(AnnouncedMeal.isResumable(plain))
        XCTAssertTrue(AnnouncedMeal.notEatenStoppedText.contains("« Je mange »"))
        XCTAssertFalse(AnnouncedMeal.notEatenStoppedText.contains("Je vais manger"))
        XCTAssertFalse(AnnouncedMeal.notEatenStoppedText.contains("—"))
    }

    func testSugarAdviceWhenForecastWithoutMealGoesUnder70() {
        let now = date(12)
        func forecast(_ values: [Double]) -> [GlucosePoint] {
            values.enumerated().map { GlucosePoint(date: now.addingTimeInterval(Double($0.offset + 1) * 30 * 60), mgdl: $0.element) }
        }
        XCTAssertFalse(AnnouncedMeal.mayGoLow(forecasts: [forecast([140, 120, 100, 90, 85, 80, 78, 76])], now: now))
        XCTAssertTrue(AnnouncedMeal.mayGoLow(forecasts: [forecast([140, 120, 100, 90, 85, 80, 78, 76]),
                                                         forecast([120, 100, 80, 69])], now: now))
        // Au-delà de 4 h : ne compte pas.
        XCTAssertFalse(AnnouncedMeal.mayGoLow(forecasts: [forecast([140, 120, 100, 90, 85, 80, 78, 76, 60])], now: now))
        // Aucune prévision : dans le doute, conseil.
        XCTAssertTrue(AnnouncedMeal.mayGoLow(forecasts: [nil, []], now: now))
    }
}

/// « Envoyer le reste » et repas plus petit que prévu (validés le 01/12/2026).
final class AutoMealRemainderTests: XCTestCase {
    /// Petit-déjeuner du 01/12 : 7 U prévus, 1,6 U envoyés, glycémie 132, cible 100, sensibilité 20, IOB 1,61.
    private let breakfast = AutoMealRemainderContext(moment: .breakfast, estimatedUnits: 7, sentUnits: 1.6, carbRatio: 5,
                                                     sensitivity: 20, target: 100, glucose: 132, insulinOnBoard: 1.61)

    func testUsualTakesSmallerOfPlannedAndComputed() {
        let r = AutoMealRemainder.make(breakfast, size: .usual, carbs: nil)
        XCTAssertEqual(r.planned, 5.4, accuracy: 1e-9)
        XCTAssertEqual(r.computed!, 7 + 1.6 - 1.61, accuracy: 1e-9)
        XCTAssertEqual(r.units, 5.4, accuracy: 1e-9)
        XCTAssertTrue(r.explanation.hasPrefix("Prévu 7 U − déjà envoyé 1,6 U = 5,4 U"))
    }

    func testSizeAndCarbs() {
        XCTAssertEqual(AutoMealRemainder.make(breakfast, size: .smaller, carbs: nil).units, 3.3, accuracy: 1e-9)   // 4,9 − 1,6
        XCTAssertEqual(AutoMealRemainder.make(breakfast, size: .larger, carbs: nil).units, 7.5, accuracy: 1e-9)    // 9,1 − 1,6
        // 20 g au ratio 5 : 4 U − 1,6 = 2,4 U.
        XCTAssertEqual(AutoMealRemainder.make(breakfast, size: .larger, carbs: 20).units, 2.4, accuracy: 1e-9)
    }

    func testFallingGlucoseLimitsDose() {
        var low = breakfast
        low.glucose = 80                         // 7 − 1 − 1,61 = 4,39
        XCTAssertEqual(AutoMealRemainder.make(low, size: .usual, carbs: nil).units, 4.35, accuracy: 1e-9)
        low.glucose = nil
        XCTAssertEqual(AutoMealRemainder.make(low, size: .usual, carbs: nil).units, 0)
    }

    func testExcessAndCarbs() {
        // Repas de 10 g au ratio 5 (2 U), glycémie à la cible, 4 U actives : 2 U de trop, 10 g à prévoir.
        let excess = AutoMealExcess.excess(mealUnits: 2, correction: 0, deductedInsulin: 4)
        XCTAssertEqual(excess!, 2, accuracy: 1e-9)
        XCTAssertEqual(AutoMealExcess.carbs(for: 2, carbRatio: 5), 10)
        XCTAssertNil(AutoMealExcess.excess(mealUnits: 2, correction: 0, deductedInsulin: 2.1))
        XCTAssertEqual(AutoMealExcess.cutMinutes(units: 2, scheduledRate: 1), 120)
        XCTAssertEqual(AutoMealExcess.cutMinutes(units: 0.4, scheduledRate: 1), 30)
        XCTAssertEqual(AutoMealExcess.cutMinutes(units: 1, scheduledRate: 1), 60)
    }
}

/// v98 : la saisie détaillée reprend le repas automatique (calcul pur).
final class EnteredMealTakeoverTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var now: Date { start.addingTimeInterval(30 * 60) }

    private func episode(sent: Double, announced: Bool = false) -> AutoMealEpisode {
        var e = AutoMealEpisode(moment: .lunch, mealTime: start, start: start, estimatedUnits: 8, baselineGlucose: 120)
        e.sentUnits = sent
        if announced { e.announcedType = .usual }
        return e
    }

    private func meal(_ carbs: Double, id: String = "a", at offset: TimeInterval = 600) -> MealRecord {
        MealRecord(date: start.addingTimeInterval(offset), carbs: carbs, moment: .lunch, id: id)
    }

    private func takeOver(_ e: AutoMealEpisode, _ meals: [MealRecord], forecast: Double? = 90,
                          maxBolus: Double? = 30) -> EnteredMealTakeover {
        AutoMealDosing.takeOverEntered(episode: e, meals: meals, carbRatio: 10, minimumForecast: forecast,
                                       maxBolus: maxBolus, now: now)
    }

    func testEnteredMealRetargetsTotal() {
        guard case .retarget(let revised) = takeOver(episode(sent: 2), [meal(60)]) else { return XCTFail("retarget attendu") }
        XCTAssertEqual(revised.estimatedUnits, 6, accuracy: 0.001)
        XCTAssertEqual(revised.enteredMealID, "a")
        XCTAssertEqual(revised.enteredCarbs, 60)
        XCTAssertEqual(revised.sentUnits, 2)
    }

    func testEnteredSmallerThanSentStops() {
        XCTAssertEqual(takeOver(episode(sent: 3), [meal(20)], forecast: 90), .stop(.enteredSmaller, warnHypo: false))
        XCTAssertEqual(takeOver(episode(sent: 3), [meal(20)], forecast: 65), .stop(.enteredSmaller, warnHypo: true))
    }

    func testEditedMealRetargetsAgain() {
        guard case .retarget(let first) = takeOver(episode(sent: 2), [meal(60)]) else { return XCTFail() }
        XCTAssertEqual(takeOver(first, [meal(60)]), .none)
        guard case .retarget(let second) = takeOver(first, [meal(80)]) else { return XCTFail("retarget attendu") }
        XCTAssertEqual(second.estimatedUnits, 8, accuracy: 0.001)
        XCTAssertEqual(second.enteredCarbs, 80)
    }

    func testRemovedMealStops() {
        guard case .retarget(let first) = takeOver(episode(sent: 2), [meal(60)]) else { return XCTFail() }
        XCTAssertEqual(takeOver(first, [], forecast: 65), .stop(.mealRemoved, warnHypo: true))
        XCTAssertEqual(takeOver(episode(sent: 2), []), .none)
    }

    func testAnnouncementOwnMealIgnored() {
        let own = meal(60, id: "own", at: 30)
        XCTAssertEqual(takeOver(episode(sent: 2, announced: true), [own]), .none)
    }

    func testCeilingCapsTotal() {
        guard case .retarget(let revised) = takeOver(episode(sent: 2), [meal(400)]) else { return XCTFail("retarget attendu") }
        XCTAssertEqual(revised.estimatedUnits, 25, accuracy: 0.001)
    }

    func testMaxBolusCapsTotalAndSetsSurplus() {
        guard case .retarget(let revised) = takeOver(episode(sent: 2), [meal(100)], maxBolus: 6) else { return XCTFail("retarget attendu") }
        XCTAssertEqual(revised.estimatedUnits, 6, accuracy: 0.001)
        XCTAssertEqual(revised.surplusUnits ?? 0, 4, accuracy: 0.001)
    }

    func testUnreadableMaxBolusRefuses() {
        XCTAssertEqual(takeOver(episode(sent: 2), [meal(60)], maxBolus: nil), .none)
        XCTAssertEqual(takeOver(episode(sent: 2), [meal(60)], maxBolus: 0), .none)
    }

    func testOldEpisodeDecodes() throws {
        let data = try JSONEncoder().encode(episode(sent: 1))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "enteredMealID")
        object.removeValue(forKey: "enteredCarbs")
        object.removeValue(forKey: "journalDate")
        let old = try JSONDecoder().decode(AutoMealEpisode.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.enteredMealID)
        XCTAssertNil(old.enteredCarbs)
    }
}
