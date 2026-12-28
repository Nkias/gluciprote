import XCTest
@testable import LoopV4Kit

final class SplitBolusRunnerTests: XCTestCase {
    private var dir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("split-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func runner() -> SplitBolusRunner {
        let r = SplitBolusRunner(directory: dir)
        r.limits = { (0.05, 25) }
        return r
    }

    private final class Box { var sent: [Double] = []; var logs: [(String, Bool)] = []; var pending: ((SplitSendResult) -> Void)? }

    private func env(_ box: Box, forecast: Double? = 120, glucose: Date?, reachable: Bool = true,
                     auto: SplitSendResult? = .delivered) -> SplitBolusEnvironment {
        SplitBolusEnvironment(minForecastMgdl: { forecast }, glucoseDate: { glucose }, pumpReachable: { reachable },
                              send: { u, _, done in box.sent.append(u); if let auto { done(auto) } else { box.pending = done } },
                              log: { box.logs.append(($0, $1)) })
    }

    func testDuoSendsHalfThenHalf() {
        let r = runner(); let b = Box()
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0))
        XCTAssertEqual(r.committedUnits, 4, accuracy: 1e-9)
        r.tick(now: t0, environment: env(b, glucose: t0))
        XCTAssertEqual(b.sent, [2])
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(b.sent, [2, 2])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.committedUnits, 0)
    }

    /// (V104) Plan d'un repas aux glucides non enregistrés : gardé sur disque, pris une seule fois, envoi incertain non crédité.
    func testUnsavedPlanSurvivesRelaunchAndIsTakenByOneRequest() throws {
        let suite = "unsaved-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(UnsavedMealPlan.stored(in: defaults))
        let b = Box(), r = runner()
        let id = try XCTUnwrap(r.start(kind: .duo, totalUnits: 6, durationMinutes: nil, now: t0)).id
        r.tick(now: t0, environment: env(b, glucose: t0))
        UnsavedMealPlan.store(UnsavedMealPlan(recordID: id, units: 6, carbs: 36, date: t0), in: defaults)
        // Relance : le reste est annulé, la part partie reste comptée.
        let relaunched = runner()
        var plan = try XCTUnwrap(UnsavedMealPlan.stored(in: defaults))
        XCTAssertEqual(plan.unitsForMeal(carbs: 36.4, record: relaunched.record, now: t0), 3)
        XCTAssertEqual(plan.confirmedUnits(try XCTUnwrap(relaunched.record)), 3, accuracy: 1e-9)
        XCTAssertNil(plan.unitsForMeal(carbs: 36.5, record: relaunched.record, now: t0))
        XCTAssertNil(plan.unitsForMeal(carbs: 36, record: relaunched.record, now: t0.addingTimeInterval(UnsavedMealPlan.lifetime)))
        let request = UUID()
        plan.takenBy = request
        UnsavedMealPlan.store(plan, in: defaults)
        let taken = try XCTUnwrap(UnsavedMealPlan.stored(in: defaults))
        XCTAssertEqual(taken.unitsForMeal(carbs: 36, record: relaunched.record, now: t0, requestID: request), 3, "même demande : refusée")
        XCTAssertNil(taken.unitsForMeal(carbs: 36, record: relaunched.record, now: t0, requestID: UUID()), "autre repas : libre")
        XCTAssertNil(taken.unitsForMeal(carbs: 36, record: relaunched.record, now: t0))
        UnsavedMealPlan.store(nil, in: defaults)
        XCTAssertNil(UnsavedMealPlan.stored(in: defaults))
    }

    /// (V104) Plan remplacé par un autre : seul ce qui est parti compte pour le repas, rien si rien n'est parti.
    func testReplacedUnsavedPlanKeepsWhatReallyLeft() throws {
        defer { UnsavedMealPlan.store(nil) }
        for sends in [0, 1] {
            let b = Box(), r = runner()
            let id = try XCTUnwrap(r.start(kind: .duo, totalUnits: 6, durationMinutes: nil, now: t0)).id
            UnsavedMealPlan.store(UnsavedMealPlan(recordID: id, units: 6, carbs: 36, date: t0))
            if sends == 1 { r.tick(now: t0, environment: env(b, glucose: t0)) }
            r.cancel(now: t0)
            XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0))
            let plan = try XCTUnwrap(UnsavedMealPlan.stored())
            XCTAssertEqual(plan.unitsForMeal(carbs: 36, record: r.record, now: t0), sends == 1 ? 3 : nil)
            r.cancel(now: t0)
        }
        // Remplacé avant cette version : la dose demandée est comptée entière.
        XCTAssertEqual(UnsavedMealPlan(recordID: UUID(), units: 6, carbs: 36, date: t0).unitsForMeal(carbs: 36, record: nil, now: t0), 6)
    }

    /// (V104) Envoi sans réponse, app relancée : compté parti pour le repas, jamais crédité.
    func testUnsavedPlanDoesNotCreditAnUncertainSend() throws {
        let b = Box(), r = runner()
        let id = try XCTUnwrap(r.start(kind: .duo, totalUnits: 6, durationMinutes: nil, now: t0)).id
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let send = try XCTUnwrap(r.record?.inFlightSendID)
        XCTAssertNil(r.lastMomentRefusal(sendID: send, now: t0))
        let relaunched = try XCTUnwrap(runner().record)
        let plan = UnsavedMealPlan(recordID: id, units: 6, carbs: 36, date: t0)
        XCTAssertEqual(plan.unitsForMeal(carbs: 36, record: relaunched, now: t0), 3)
        XCTAssertEqual(plan.confirmedUnits(relaunched), 0, accuracy: 1e-9)
    }

    /// duo lancé sur la version d'essai, rien n'est parti et rien n'était dit.
    func testFirstSendNeverTriedIsAnnouncedOnceThenStillSent() throws {
        let r = runner(); let b = Box()
        let id = try XCTUnwrap(r.start(kind: .duo, totalUnits: 2.75, durationMinutes: nil, now: t0)).id
        XCTAssertNil(r.takeFirstSendLate(planID: id, now: t0.addingTimeInterval(60)))
        let late = t0.addingTimeInterval(125)
        XCTAssertTrue(try XCTUnwrap(r.takeFirstSendLate(planID: id, now: late)).contains("1,35 U"))
        XCTAssertNil(r.takeFirstSendLate(planID: id, now: late), "une seule annonce")
        XCTAssertEqual(r.committedUnits, 2.75, accuracy: 1e-9)
        r.tick(now: late, environment: env(b, glucose: late))
        XCTAssertEqual(b.sent.count, 1)
        XCTAssertEqual(b.sent[0], 1.35, accuracy: 1e-9)
        XCTAssertNil(r.record?.note, "l'annonce disparaît une fois l'envoi livré")
    }

    /// V103 : premier envoi essayé puis reporté (pompe injoignable) : annoncé aussi, avec la raison, une seule fois.
    func testPostponedFirstSendIsAnnouncedWithReason() throws {
        for kind in [SplitBolusKind.duo, .square] {
            let r = runner(); let b = Box()
            let id = try XCTUnwrap(r.start(kind: kind, totalUnits: 4, durationMinutes: kind == .square ? 120 : nil, now: t0)).id
            r.tick(now: t0, environment: env(b, glucose: t0, reachable: false))
            XCTAssertEqual(b.sent, [])
            let late = t0.addingTimeInterval(125)
            let text = try XCTUnwrap(r.takeFirstSendLate(planID: id, now: late))
            XCTAssertTrue(text.contains("n'est pas encore parti"), text)
            XCTAssertTrue(text.contains("pompe injoignable"), text)
            r.tick(now: late, environment: env(b, glucose: late, reachable: false))
            XCTAssertNil(r.takeFirstSendLate(planID: id, now: late.addingTimeInterval(60)), "une seule annonce")
            r.cancel(now: late)
        }
    }

    /// V103 : un dernier envoi non confirmé n'est jamais présenté comme « terminé ».
    func testUncertainLastSendAsksToCheckThePump() throws {
        let r = runner(); let b = Box()
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0))
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1, auto: .uncertain))
        XCTAssertFalse(r.isActive)
        let card = try XCTUnwrap(SplitBolusStatus(record: r.record, now: r.record?.endedAt ?? t1))
        XCTAssertEqual(card.phase, .stopped)
        XCTAssertTrue(card.title.contains("à vérifier dans la pompe"), card.title)
    }

    func testNoLateAnnouncementWhenSentOrOtherPlan() throws {
        let r = runner(); let b = Box()
        let id = try XCTUnwrap(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)).id
        XCTAssertNil(r.takeFirstSendLate(planID: UUID(), now: t0.addingTimeInterval(300)))
        r.tick(now: t0, environment: env(b, glucose: t0))
        XCTAssertNil(r.takeFirstSendLate(planID: id, now: t0.addingTimeInterval(300)))
    }

    func testRefusalKnownBeforeFaceID() {
        let r = runner()
        XCTAssertNil(r.refusal(totalUnits: 10))
        XCTAssertNotNil(r.refusal(totalUnits: 26))
        r.limits = { (0.1, 25) }
        XCTAssertTrue(r.refusal(totalUnits: 10)?.contains("0,1 U") == true)
        r.limits = { (0.05, 25) }
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        XCTAssertNotNil(r.refusal(totalUnits: 1))
    }

    func testSummarySaysWhatLeavesNowAndLater() throws {
        let paris = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let duo = SplitBolusPlan(kind: .duo, totalUnits: 2.75, durationMinutes: nil, start: t0, settings: SplitBolusSettings())
        XCTAssertEqual(duo.summary(timeZone: paris), "1,35 U maintenant, 1,4 U à \(LoopActions.time(t0.addingTimeInterval(1800), paris)).")
        let square = SplitBolusPlan(kind: .square, totalUnits: 6, durationMinutes: 90, start: t0, settings: SplitBolusSettings())
        XCTAssertTrue(square.summary(timeZone: paris).hasPrefix("\(square.sends.count) envois, un toutes les \(square.intervalMinutes) min : "))
    }

    func testForecastBelowFloorCancelsRestWithAlert() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, forecast: 65, glucose: t1))
        XCTAssertEqual(b.sent, [2])
        XCTAssertFalse(r.isActive)
        XCTAssertTrue(r.record?.needsAlert == true)
        XCTAssertTrue(b.logs.contains { $0.1 })
    }

    func testUnknownForecastCancelsRest() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, forecast: nil, glucose: t0))
        XCTAssertEqual(b.sent, [])
        XCTAssertFalse(r.isActive)
    }

    func testPumpUnreachableIsCaughtUpInOneSingleNextSend() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, reachable: false))
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
        XCTAssertEqual(r.committedUnits, 4, accuracy: 1e-9, "rien n'est perdu")
        // 30 min plus tard : le 2e envoi rattrape le 1er, UN seul envoi de 4 U (total jamais dépassé).
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(b.sent, [4])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.plan.sentUnits ?? 0, 4, accuracy: 1e-9)
    }

    func testUncertainCountsAsSentAndCancelsRest() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: .uncertain))
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
        XCTAssertTrue(r.record?.needsAlert == true)
    }

    func testNotSentIsCaughtUpOnNextSend() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: .notSent))
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred, "rien n'est parti : rattrapé")
        XCTAssertEqual(r.record?.plan.sends[1].status, .pending)
        XCTAssertEqual(r.record?.plan.sends[1].units ?? 0, 4, accuracy: 1e-9)
    }

    func testInFlightBlocksSecondSendAndSurvivesRelaunchAsUncertain() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        XCTAssertEqual(b.sent, [2], "un seul envoi en vol à la fois")
        XCTAssertEqual(r.committedUnits, 4, accuracy: 1e-9, "l'envoi en vol reste compté")
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: r.record!.inFlightSendID!, now: t0))   // envoi réservé
        let reopened = SplitBolusRunner(directory: dir)
        XCTAssertFalse(reopened.isActive)
        XCTAssertEqual(reopened.record?.plan.sends[0].status, .sent)
        XCTAssertEqual(reopened.record?.plan.sends[1].status, .cancelled)
        XCTAssertTrue(reopened.record?.unseenInterruption == true)
    }

    func testIdlePlanIsInterruptedAfterRelaunch() {
        let r = runner()
        r.start(kind: .square, totalUnits: 6, durationMinutes: 90, now: t0)
        let reopened = SplitBolusRunner(directory: dir)
        XCTAssertFalse(reopened.isActive, "jamais de reprise automatique")
        XCTAssertEqual(reopened.committedUnits, 0)
        let notice = reopened.takeInterruptionNotice()
        XCTAssertTrue(notice?.contains("6,00 U non envoyés") == true, notice ?? "nil")
        XCTAssertNil(reopened.takeInterruptionNotice(), "annoncée une seule fois")
    }

    func testSecondStartRefusedWhileActiveAndManualCancel() {
        let r = runner()
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0))
        XCTAssertNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0))
        r.cancel(now: t0)
        XCTAssertFalse(r.isActive)
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0))
    }

    func testStaleGlucoseCancels() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0.addingTimeInterval(-20 * 60)))
        XCTAssertEqual(b.sent, [])
        XCTAssertFalse(r.isActive)
    }

    func testSettingsPersist() {
        let r = runner()
        var s = r.settings; s.duoIntervalMinutes = 45; r.settings = s
        XCTAssertEqual(SplitBolusRunner(directory: dir).settings.duoIntervalMinutes, 45)
    }

    func testTotalAboveMaxBolusRefused() {
        let r = runner()
        XCTAssertNil(r.start(kind: .duo, totalUnits: 30, durationMinutes: nil, now: t0))
        XCTAssertNotNil(r.startRefusal)
        r.limits = { (0.05, nil) }
        XCTAssertNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0))
        r.limits = { (0.1, 25) }
        XCTAssertNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0))
    }

    func testCancelAfterInFlightRefusesLastMoment() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        XCTAssertNil(r.lastMomentRefusal(sendID: id, now: t0))
        r.cancel(now: t0)
        XCTAssertNotNil(r.lastMomentRefusal(sendID: id, now: t0))
        // la livraison déjà partie reste comptée
        b.pending?(.delivered)
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
    }

    func testLastMomentForecastBelow70CancelsAndUnknownCancels() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.observe(forecastMinMgdl: 60, glucoseDate: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        XCTAssertNotNil(r.lastMomentRefusal(sendID: id, now: t0))
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
    }

    /// V104 : annulé au dernier contrôle, l'émetteur répond « non parti » : le motif reste affiché et il est annoncé une fois.
    func testCancelledAtLastMomentKeepsReasonAndIsAnnounced() throws {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = try XCTUnwrap(r.record?.inFlightSendID)
        r.observe(forecastMinMgdl: 60, glucoseDate: t0)
        let why = try XCTUnwrap(r.lastMomentRefusal(sendID: id, now: t0))
        b.pending?(.notSent)
        XCTAssertEqual(r.record?.note, why)
        XCTAssertEqual(r.record?.plan.sends.map(\.status), [.cancelled, .cancelled])
        XCTAssertEqual(b.logs.filter(\.1).map(\.0), [why])
        XCTAssertFalse(r.isActive)
        let later = t0.addingTimeInterval(3600)
        r.tick(now: later, environment: env(b, glucose: later))
        XCTAssertEqual(b.sent, [2], "demandé une fois, refusé au dernier contrôle, jamais redemandé")
    }

    func testStaleResponseOfOldPlanIgnored() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let oldDone = b.pending
        r.cancel(now: t0)
        oldDone?(.notSent)          // l'ancien envoi répond : plan terminé
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0))
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        oldDone?(.delivered)         // réponse tardive de l'ancien envoi : ignorée
        XCTAssertNotNil(r.record?.inFlightSendID)
        XCTAssertEqual(r.record?.plan.sends[0].status, .pending)
    }

    func testBlockedReasonPostponesSendOntoNext() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        var e = env(b, glucose: t0)
        e.blockedReason = { "reste en attente" }
        r.tick(now: t0, environment: e)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
        XCTAssertEqual(r.committedUnits, 4, accuracy: 1e-9)
    }

    func testCancelStopsTimerHookAndPlanSendMarker() {
        let r = runner(); let b = Box()
        let stopped = expectation(description: "onChange")
        r.onChange = { stopped.fulfill() }
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: UUID(), now: t0), "identifiant inconnu : pas un envoi du plan")
        r.cancel(now: t0)
        wait(for: [stopped], timeout: 2)
        XCTAssertFalse(r.hasPendingSends)
        XCTAssertNotNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: t0))
    }

    func testCancelAfterReservationStillFollowsInFlightSend() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: t0))   // réservation
        r.cancel(now: t0)
        XCTAssertEqual(r.record?.inFlightSendID, id, "toujours suivi comme envoi en vol")
        XCTAssertEqual(r.record?.plan.sends[0].status, .pending)
        r.resolve(sendID: id, result: .delivered, now: t0, environment: env(b, glucose: t0))
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
        XCTAssertFalse(r.isActive)
    }

    func testCancelBeforeReservationRefusesSend() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        r.cancel(now: t0)
        XCTAssertNotNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: t0))
    }

    func testNoReplyBecomesUncertainAfterFiveMinutes() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: t0))
        r.tick(now: t0.addingTimeInterval(4 * 60), environment: env(b, glucose: t0))
        XCTAssertNotNil(r.record?.inFlightIndex, "avant 5 min : toujours en vol")
        r.tick(now: t0.addingTimeInterval(6 * 60), environment: env(b, glucose: t0))
        XCTAssertNil(r.record?.inFlightIndex)
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
        XCTAssertEqual(r.record?.needsAlert, true)
        XCTAssertEqual(r.record?.note, "Bolus duo : envoi non confirmé, vérifier la pompe.")
        XCTAssertFalse(r.isActive)
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0.addingTimeInterval(7 * 60)))
        r.resolve(sendID: id, result: .delivered, now: t0.addingTimeInterval(8 * 60), environment: env(b, glucose: t0))
        XCTAssertEqual(r.record?.plan.sends[0].status, .pending, "réponse tardive ignorée")
    }


    func testUncertainReserveExpiresAfterSixHoursAndSurvivesNewPlan() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: r.record!.inFlightSendID!, now: t0))
        r.tick(now: t0.addingTimeInterval(6 * 60), environment: env(b, glucose: t0))   // expiration 5 min
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 2, durationMinutes: nil, now: t0.addingTimeInterval(7 * 60)))
        XCTAssertEqual(r.committedUnits, 2 + 2, accuracy: 1e-9, "nouveau plan : la réserve est conservée")
        let since = r.record!.reserves![0].since
        r.expireReserves(now: since.addingTimeInterval(6 * 3600 + 60))
        XCTAssertNil(r.record?.reserves)
    }

    func testCancelBeforeReservationClearsInFlightAndEndsPlan() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        XCTAssertNotNil(r.record?.inFlightIndex)
        r.cancel(now: t0)
        XCTAssertNil(r.record?.inFlightIndex)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }


    func testRelaunchBeforeReservationLeavesNoReserve() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        r.recoverAfterRelaunch(now: t0)
        XCTAssertNil(r.record?.reserves)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }

    func testRelaunchAfterReservationKeepsReserve() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        r.observe(forecastMinMgdl: 120, glucoseDate: Date())
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: Date()))
        r.recoverAfterRelaunch(now: Date())
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
    }

    private func reserved(_ r: SplitBolusRunner, _ b: Box) -> UUID {
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        r.observe(forecastMinMgdl: 120, glucoseDate: Date())
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: Date()))
        return id
    }

    func testCancelAfterReservationThenAbandonBeforeCallLeavesNoReserve() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        r.cancel(now: Date())
        XCTAssertNotNil(r.record?.inFlightIndex, "avant la dernière vérification l'envoi reste suivi en vol")
        XCTAssertNotNil(r.abandonIfCancelledBeforeCall(sendID: id))
        XCTAssertNil(r.record?.inFlightIndex)
        XCTAssertNil(r.record?.reserves)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }

    func testNoCancelMeansCallProceedsAndStaysInFlight() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        XCTAssertNil(r.abandonIfCancelledBeforeCall(sendID: id))
        XCTAssertNotNil(r.record?.inFlightIndex)
        XCTAssertEqual(r.committedUnits, 4, accuracy: 1e-9)
        XCTAssertNil(r.abandonIfCancelledBeforeCall(sendID: UUID()), "autre identifiant : sans effet")
    }

    func testCancelAfterCallStartedIsNotAnAbandonAfterResolution() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        r.resolve(sendID: id, result: .delivered, now: Date(), environment: env(b, glucose: t0))
        r.cancel(now: Date())
        XCTAssertNil(r.abandonIfCancelledBeforeCall(sendID: id))
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
    }



    func testReserveOnlyRemovedByExpiryNeverByForeignBolusEvenAfterRelaunch() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        let since = r.record!.reservedAt!
        r.resolve(sendID: id, result: .uncertain, now: since, environment: env(b, glucose: t0))
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
        r.expireReserves(now: since.addingTimeInterval(60))
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9, "un bolus du journal ne retire jamais la réserve")
        let reopened = SplitBolusRunner(directory: dir)               // relance : les marques en mémoire sont perdues
        reopened.expireReserves(now: since.addingTimeInterval(2 * 3600))
        XCTAssertEqual(reopened.committedUnits, 2, accuracy: 1e-9, "même après relance et plus d'une heure")
        reopened.expireReserves(now: since.addingTimeInterval(6 * 3600 + 1))
        XCTAssertEqual(reopened.committedUnits, 0, accuracy: 1e-9)
    }

    func testErrorAfterCallStartedIsUncertainNotNotSent() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        r.markCallStarted(sendID: id)
        r.resolve(sendID: id, result: .notSent, now: Date(), environment: env(b, glucose: t0))
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
        XCTAssertEqual(r.record?.needsAlert, true)
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
        XCTAssertFalse(r.isActive)
    }

    func testErrorBeforeCallStaysNotSent() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        r.resolve(sendID: id, result: .notSent, now: Date(), environment: env(b, glucose: t0))
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
        XCTAssertEqual(r.record?.plan.sends[1].units ?? 0, 4, accuracy: 1e-9)
        XCTAssertNil(r.record?.reserves)
    }

    func testStaleForecastPostponesSlotAtTick() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        var e = env(b, glucose: t0)
        let fd = t0.addingTimeInterval(-10 * 60); e.forecastDate = { fd }
        r.tick(now: t0, environment: e)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
        XCTAssertTrue(r.record?.note?.contains("périmée") == true)
    }

    func testForecastOlderThanGlucosePostponesSlot() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        var e = env(b, glucose: t0)
        let fd = t0.addingTimeInterval(-60); e.forecastDate = { fd }
        r.tick(now: t0, environment: e)
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
    }

    func testStaleForecastAtLastMomentPostponesAndRequestsRefresh() {
        let r = runner(); let b = Box()
        let asked = expectation(description: "recalcul demandé")
        r.requestForecast = { asked.fulfill() }
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        let now = Date()
        r.observe(forecastMinMgdl: 120, glucoseDate: now.addingTimeInterval(-600), forecastDate: now.addingTimeInterval(-400))
        XCTAssertNotNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: now))
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
        XCTAssertNil(r.record?.reservedAt)
        wait(for: [asked], timeout: 2)
    }

    func testFreshForecastBelowSeventyCancelsRestWithAlert() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        let now = Date()
        r.observe(forecastMinMgdl: 65, glucoseDate: now.addingTimeInterval(-60), forecastDate: now.addingTimeInterval(-30))
        XCTAssertNotNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: now))
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
        XCTAssertEqual(r.record?.needsAlert, true)
    }

    // MARK: Rattrapage, plafond, bolus étranger (règles 2 et 3 retenues)

    func testStaleForecastCaughtUpOnNextSendThenOneSend() {
        let r = runner(); let b = Box()
        r.start(kind: .square, totalUnits: 1, durationMinutes: 60, now: t0)   // 9 envois, 7 min
        var e = env(b, glucose: t0)
        let old = t0.addingTimeInterval(-10 * 60); e.forecastDate = { old }
        r.tick(now: t0, environment: e)
        XCTAssertEqual(b.sent, [])
        let t1 = t0.addingTimeInterval(7 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(b.sent.count, 1, "un envoi qui rattrape reste UN envoi")
        XCTAssertEqual(b.sent[0], 0.2, accuracy: 1e-9, "unités de l'envoi 1 (0,10) plus celles de l'envoi 2 (0,10)")
        XCTAssertEqual(r.record!.plan.sentUnits + r.committedUnits, 1, accuracy: 1e-9, "total jamais dépassé")
    }

    func testLastSendIsCaughtUpAtNextTickWithFreshForecast() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        var stale = env(b, glucose: t1)
        let old = t1.addingTimeInterval(-10 * 60); stale.forecastDate = { old }
        r.tick(now: t1, environment: stale)
        XCTAssertEqual(b.sent, [2], "dernier envoi sauté faute de prévision fraîche")
        XCTAssertTrue(r.isActive, "il reste à rattraper")
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
        let t2 = t1.addingTimeInterval(60)
        r.tick(now: t2, environment: env(b, glucose: t2))
        XCTAssertEqual(b.sent, [2, 2], "rattrapage au prochain tick avec prévision fraîche")
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.plan.sentUnits ?? 0, 4, accuracy: 1e-9)
    }

    func testLastSendCatchUpExpiresAfterThirtyMinutes() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1, reachable: false))
        XCTAssertTrue(r.isActive)
        let t2 = t1.addingTimeInterval(31 * 60)
        r.tick(now: t2, environment: env(b, glucose: t2))
        XCTAssertEqual(b.sent, [2], "borne de sécurité : plus rattrapable")
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.needsAlert, true)
    }

    func testForecastBelow70StillCancelsRestAfterPostponement() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, reachable: false))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, forecast: 65, glucose: t1))
        XCTAssertEqual(b.sent, [])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }

    func testPerSendCapKeepsSurplusPostponed() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)   // 2 + 2
        r.limits = { (0.05, 3) }   // le bolus maximal baisse après le lancement : 2 + 2 rattrapés = 4 U > 3 U
        r.tick(now: t0, environment: env(b, glucose: t0, reachable: false))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(b.sent, [3], "jamais plus que le bolus maximal en un envoi")
        XCTAssertTrue(r.isActive, "le surplus reste reporté")
        XCTAssertEqual(r.committedUnits, 1, accuracy: 1e-9)
        let t2 = t1.addingTimeInterval(30 * 60)
        r.tick(now: t2, environment: env(b, glucose: t2))
        XCTAssertEqual(b.sent, [3, 1])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.plan.sentUnits ?? 0, 4, accuracy: 1e-9)
    }

    func testForeignBolusDoesNotSkipSlotAnymore() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        let id = r.record!.inFlightSendID!
        let now = Date()
        r.observe(forecastMinMgdl: 120, glucoseDate: now)
        XCTAssertNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: now), "un autre bolus ne refuse plus l'envoi")
        XCTAssertNotNil(r.record?.reservedAt)
        XCTAssertEqual(r.record?.plan.sends[0].status, .pending)
    }

    func testEnvironmentWithoutBolusJournalSendsNormally() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(b.sent, [2, 2])
    }

    func testBannerTexts() {
        let r = runner(); let b = Box()
        r.start(kind: .square, totalUnits: 1, durationMinutes: 60, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let rec = r.record!
        XCTAssertEqual(SplitBolusStatus(record: rec, now: t0)?.amounts, "Envoyé 0,10 U · Reste 0,90 U · Total 1,00 U")
        let c = SplitBolusBannerView.confirmationText(rec)
        XCTAssertEqual(c.title, "Interrompre le bolus carré ?")
        XCTAssertEqual(c.message, "Les 0,90 U restantes ne seront pas envoyées. Un envoi déjà transmis à la pompe peut encore se terminer.")
    }

    func testCardDuoFromStartToFourHoursAfterEnd() throws {
        let r = runner(); let b = Box(); let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func hour(_ d: Date) -> String { LoopActions.time(d, utc) }
        r.start(kind: .duo, totalUnits: 4.3, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        let active = try XCTUnwrap(SplitBolusStatus(record: r.record, now: t0, timeZone: utc))
        XCTAssertEqual(active.phase, .active)
        XCTAssertEqual(active.title, "Bolus duo en cours")
        XCTAssertEqual(active.amounts, "Envoyé 2,15 U · Reste 2,15 U · Total 4,30 U")
        XCTAssertEqual(active.next, "Prochain envoi : 2,15 U à \(hour(t1))")
        XCTAssertEqual(active.progress, 0.5, accuracy: 1e-9)
        XCTAssertEqual(SplitBolusStatus(record: r.record, now: t1.addingTimeInterval(120), timeZone: utc)?.next,
                       "Prochain envoi : 2,15 U en attente, prévu à \(hour(t1))")
        r.clock = { t1 }
        r.tick(now: t1, environment: env(b, glucose: t1))
        let ended = try XCTUnwrap(r.record?.endedAt)
        let done = try XCTUnwrap(SplitBolusStatus(record: r.record, now: ended, timeZone: utc))
        XCTAssertEqual(done.phase, .done)
        XCTAssertEqual(done.title, "Bolus duo terminé à \(hour(t1)) : 4,30 U envoyées")
        XCTAssertNotNil(SplitBolusStatus(record: r.record, now: ended.addingTimeInterval(4 * 3600 - 1), timeZone: utc))
        XCTAssertNil(SplitBolusStatus(record: r.record, now: ended.addingTimeInterval(4 * 3600), timeZone: utc))
    }

    func testCardSquareShowsLastSendAndStopReason() throws {
        let r = runner(); let b = Box(); let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        r.start(kind: .square, totalUnits: 3, durationMinutes: 60, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let last = try XCTUnwrap(r.record?.plan.sends.last?.date)
        XCTAssertEqual(SplitBolusStatus(record: r.record, now: t0, timeZone: utc)?.next?.hasSuffix("· fin à \(LoopActions.time(last, utc))"), true)
        let sent = try XCTUnwrap(r.record?.plan.sentUnits)
        r.clock = { self.t0.addingTimeInterval(60) }
        r.cancel(now: t0.addingTimeInterval(60))
        let stopped = try XCTUnwrap(SplitBolusStatus(record: r.record, now: t0.addingTimeInterval(120), timeZone: utc))
        XCTAssertEqual(stopped.phase, .stopped)
        XCTAssertEqual(stopped.amounts, "\(SplitBolusStatus.units(sent)) envoyées sur 3,00 U, \(SplitBolusStatus.units(3 - sent)) non envoyées")
        XCTAssertNotNil(stopped.note)
    }

    func testInterruptFromBannerCancelsRest() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        r.cancel(now: t0)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }

    // MARK: Annulation atomique, reste de repas, alerte pompe

    func testCancelBeforeCallStartedNothingLeaves() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        XCTAssertTrue(r.cancel(now: Date()), "réservé : l'appelant est prévenu qu'un envoi peut encore se terminer")
        XCTAssertFalse(r.markCallStarted(sendID: id), "annulé avant la marque : rien ne part")
        XCTAssertNil(r.record?.inFlightIndex)
        XCTAssertNil(r.record?.reserves)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }

    func testCancelAfterCallStartedCountsSendInFlight() {
        let r = runner(); let b = Box()
        let id = reserved(r, b)
        XCTAssertTrue(r.markCallStarted(sendID: id))
        XCTAssertTrue(r.cancel(now: Date()))
        XCTAssertTrue(r.record?.note?.contains("peut encore se terminer") == true)
        XCTAssertEqual(r.record?.inFlightSendID, id)
        r.resolve(sendID: id, result: .delivered, now: Date(), environment: env(b, glucose: t0))
        XCTAssertEqual(r.record?.plan.sends[0].status, .sent)
        XCTAssertFalse(r.isActive)
    }

    func testCancelWithoutReservationDoesNotClaimInFlight() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0, auto: nil))
        XCTAssertFalse(r.cancel(now: t0))
    }

    func testPendingMealRemainderRefusesLastMomentAndPostpones() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        var blocked = false
        var e = env(b, glucose: t0, auto: nil)
        e.blockedReason = { blocked ? "un envoi du reste d'un repas est en attente" : nil }
        r.observe(forecastMinMgdl: 120, glucoseDate: t0)
        r.tick(now: t0, environment: e)
        let id = r.record!.inFlightSendID!
        blocked = true   // un reste est admis entre le tick et le dernier contrôle
        XCTAssertNotNil(r.lastMomentRefusalIfPlanSend(sendID: id, now: t0))
        XCTAssertNil(r.record?.reservedAt)
        XCTAssertEqual(r.record?.plan.sends[0].status, .deferred)
        XCTAssertEqual(r.record?.plan.sends[1].units ?? 0, 4, accuracy: 1e-9, "unités rattrapées sur l'envoi suivant")
    }

    private func pumpDownUntilBound(_ r: SplitBolusRunner, _ b: Box) -> Date {
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1, reachable: false))
        return t1.addingTimeInterval(31 * 60)
    }

    func testPumpCauseAtBoundRaisesPumpAlert() {
        let r = runner(); let b = Box()
        var fired = 0
        r.onPumpNotResponding = { fired += 1 }
        let t2 = pumpDownUntilBound(r, b)
        r.tick(now: t2, environment: env(b, glucose: t2, reachable: false))
        XCTAssertTrue(r.pumpAlertShown)
        XCTAssertEqual(r.record?.note, SplitBolusRunner.pumpNotRespondingText)
        XCTAssertEqual(SplitBolusRunner.pumpNotRespondingText,
                       "Pompe ne répond pas. Passez en boucle ouverte, non pilotée. Bolus à faire manuellement pour pallier le problème de pompe.")
        let exp = expectation(description: "hook"); DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { exp.fulfill() }
        wait(for: [exp], timeout: 2)
        XCTAssertEqual(fired, 1)
    }

    func testOtherCauseAtBoundKeepsCurrentAlert() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        var e = env(b, glucose: t1); e.blockedReason = { "un envoi du reste d'un repas est en attente" }
        r.tick(now: t1, environment: e)
        let t2 = t1.addingTimeInterval(31 * 60)
        r.tick(now: t2, environment: env(b, glucose: t2))
        XCTAssertFalse(r.pumpAlertShown)
        XCTAssertEqual(r.record?.needsAlert, true)
        XCTAssertTrue(r.record?.note?.contains("30 min") == true)
    }

    func testCancelEverythingClearsPumpAlertAndCallsHook() {
        let r = runner(); let b = Box()
        var elsewhere = 0
        r.onCancelEverythingElse = { elsewhere += 1 }
        let t2 = pumpDownUntilBound(r, b)
        r.tick(now: t2, environment: env(b, glucose: t2, reachable: false))
        XCTAssertTrue(r.pumpAlertShown)
        r.cancelEverything(now: t2)
        XCTAssertFalse(r.pumpAlertShown)
        let exp = expectation(description: "hook"); DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { exp.fulfill() }
        wait(for: [exp], timeout: 2)
        XCTAssertEqual(elsewhere, 1)
    }

    func testNotSentByPumpErrorThenBoundRaisesPumpAlert() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1, auto: nil))
        let id = r.record!.inFlightSendID!
        r.markPumpNotSent(sendID: id)
        r.resolve(sendID: id, result: .notSent, now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(r.record?.lastPostponeWasPump, true)
        let t2 = t1.addingTimeInterval(31 * 60)
        r.tick(now: t2, environment: env(b, glucose: t2))
        XCTAssertTrue(r.pumpAlertShown)
    }

    /// (V104) Pompe jamais jointe après `markCallStarted` : `markCallNotMade`, l'envoi est reporté et non incertain.
    func testCallNotMadeAfterStartedIsPostponedNotUncertain() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1, auto: nil))
        let id = r.record!.inFlightSendID!
        r.observe(forecastMinMgdl: 120, glucoseDate: t1)
        XCTAssertNil(r.lastMomentRefusal(sendID: id, now: t1))
        XCTAssertTrue(r.markCallStarted(sendID: id))
        r.markCallNotMade(sendID: id)
        r.markPumpNotSent(sendID: id)
        r.resolve(sendID: id, result: .notSent, now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(r.record?.plan.sends[1].status, .pending, "à rattraper, pas parti")
        XCTAssertNil(r.record?.inFlightSendID)
        XCTAssertEqual(r.record?.lastPostponeWasPump, true)
        XCTAssertTrue((r.record?.reserves ?? []).isEmpty, "aucune réserve d'insuline incertaine")
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
    }

    /// (V104) Plan annulé pendant l'appel, puis pompe jamais jointe : annulé, jamais rattrapé, jamais incertain.
    func testCallNotMadeAfterCancelIsCancelled() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, glucose: t1, auto: nil))
        let id = r.record!.inFlightSendID!
        r.observe(forecastMinMgdl: 120, glucoseDate: t1)
        XCTAssertNil(r.lastMomentRefusal(sendID: id, now: t1))
        XCTAssertTrue(r.markCallStarted(sendID: id))
        r.cancel(now: t1)
        r.markCallNotMade(sendID: id)
        r.markPumpNotSent(sendID: id)
        r.resolve(sendID: id, result: .notSent, now: t1, environment: env(b, glucose: t1))
        XCTAssertEqual(r.record?.plan.sends[1].status, .cancelled)
        XCTAssertNil(r.record?.inFlightSendID)
        XCTAssertTrue((r.record?.reserves ?? []).isEmpty)
    }

    func testBannerConfirmationMentionsSendAlreadyTransmitted() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        XCTAssertTrue(SplitBolusBannerView.confirmationText(r.record!).message.contains("déjà transmis à la pompe"))
    }

    // MARK: Plan d'un repas (V104)

    private func mealEnv(_ box: Box, forecast: Double = 120, date: Date) -> SplitBolusEnvironment {
        var e = env(box, forecast: forecast, glucose: date)
        e.forecastDate = { date }
        return e
    }

    func testMealPlanWaitsForForecastWithCarbs() throws {
        let r = runner(); let b = Box()
        let asked = expectation(description: "calcul demandé")
        asked.assertForOverFulfill = false
        r.requestForecast = { asked.fulfill() }
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0, forecastAfter: t0))
        var old = env(b, glucose: t0)
        old.forecastDate = { [t0] in t0.addingTimeInterval(-60) }
        r.tick(now: t0, environment: old)
        wait(for: [asked], timeout: 2)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(r.record?.plan.sends.map(\.status), [.pending, .pending], "ni envoi ni report")
        r.tick(now: t0.addingTimeInterval(30), environment: mealEnv(b, date: t0.addingTimeInterval(20)))
        XCTAssertEqual(b.sent, [2])
        XCTAssertNil(r.record?.forecastAfter)
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
    }

    func testMealPlanForecastBelowFloorCancelsBeforeFirstSend() {
        let r = runner(); let b = Box()
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0, forecastAfter: t0))
        r.tick(now: t0.addingTimeInterval(30), environment: mealEnv(b, forecast: 60, date: t0.addingTimeInterval(20)))
        XCTAssertEqual(b.sent, [])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.note, "Prévision sous 70 mg/dL : le reste du bolus est annulé.")
    }

    func testMealPlanWithoutForecastCancelsAfterSixMinutes() {
        let r = runner(); let b = Box()
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0, forecastAfter: t0))
        var old = env(b, glucose: t0)
        old.forecastDate = { [t0] in t0.addingTimeInterval(-60) }
        r.tick(now: t0.addingTimeInterval(359), environment: old)
        XCTAssertTrue(r.isActive)
        r.tick(now: t0.addingTimeInterval(361), environment: old)
        XCTAssertEqual(b.sent, [])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.record?.note, SplitBolusRunner.mealForecastExpiredText)
        XCTAssertEqual(b.logs.last?.1, true, "annoncé")
    }

    func testMealPlanWaitingForForecastIsCancelledAtRelaunch() {
        XCTAssertNotNil(runner().start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0, forecastAfter: t0))
        let again = runner()
        XCTAssertFalse(again.isActive)
        XCTAssertEqual(again.committedUnits, 0)
        XCTAssertTrue(again.record?.note?.contains("4,00 U non envoyés") == true, again.record?.note ?? "nil")
    }

    /// Format V103 (sans `forecastAfter`), valeurs fictives : le fichier se relit, le plan interrompu est annoncé une fois.
    func testSplitBolusFileFromV103IsReadBack() throws {
        let start = t0.timeIntervalSinceReferenceDate
        let json = """
        {"id":"00000000-0000-0000-0000-000000000001","needsAlert":false,
         "plan":{"kind":"duo","totalUnits":4,"intervalMinutes":30,"initialLastDate":\(start + 1800),
                 "sends":[{"date":\(start),"units":2,"status":"sent","sentAt":\(start)},
                          {"date":\(start + 1800),"units":2,"status":"pending"}]}}
        """
        let decoded = try JSONDecoder().decode(SplitBolusRecord.self, from: Data(json.utf8))
        XCTAssertNil(decoded.forecastAfter)
        XCTAssertEqual(decoded.committedUnits, 2, accuracy: 1e-9)
        try Data(json.utf8).write(to: dir.appendingPathComponent("split-bolus.json"))
        let r = runner()
        XCTAssertEqual(r.record?.id, decoded.id)
        XCTAssertFalse(r.isActive)
        XCTAssertNotNil(r.takeInterruptionNotice())
        XCTAssertNil(r.takeInterruptionNotice(), "une seule annonce")
    }

}

/// V103 : envoi expiré, état non écrit, fichier incohérent, borne qui ne glisse plus, part à venir donnée à Loop.
final class SplitBolusSafetyV103Tests: XCTestCase {
    private var dir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("split-v103-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    private func runner() -> SplitBolusRunner { let r = SplitBolusRunner(directory: dir); r.limits = { (0.05, 25) }; return r }
    private func env(at date: Date) -> SplitBolusEnvironment {
        SplitBolusEnvironment(minForecastMgdl: { 120 }, glucoseDate: { date }, pumpReachable: { true }, send: { _, _, _ in }, log: { _, _ in })
    }

    func testExpiredSendCannotStartAnymore() throws {
        let r = runner(); r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.observe(forecastMinMgdl: 120, glucoseDate: t0); r.tick(now: t0, environment: env(at: t0))
        let id = try XCTUnwrap(r.record?.inFlightSendID)
        XCTAssertNil(r.lastMomentRefusal(sendID: id, now: t0))
        let late = t0.addingTimeInterval(6 * 60)
        r.tick(now: late, environment: env(at: late))
        XCTAssertFalse(r.markCallStarted(sendID: id), "déjà compté incertain : il ne part plus")
        XCTAssertEqual(r.committedUnits, 2, accuracy: 1e-9)
        XCTAssertTrue(r.markCallStarted(sendID: UUID()), "un bolus hors plan n'est pas concerné")
    }

    func testUnwrittenStateRefusesStartAndReservation() throws {
        let r = runner(); r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.observe(forecastMinMgdl: 120, glucoseDate: t0); r.tick(now: t0, environment: env(at: t0))
        let id = try XCTUnwrap(r.record?.inFlightSendID)
        try FileManager.default.removeItem(at: dir)
        XCTAssertNotNil(r.lastMomentRefusal(sendID: id, now: t0))
        XCTAssertNil(r.record?.reservedAt)
        let other = SplitBolusRunner(directory: dir.appendingPathComponent("absent")); other.limits = { (0.05, 25) }
        XCTAssertNil(other.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)); XCTAssertNotNil(other.startRefusal)
    }

    func testInconsistentFileNeverCrashes() throws {
        let r = runner(); r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        var record = try XCTUnwrap(r.record)
        record.inFlightIndex = 9; record.inFlightSendID = UUID(); record.reservedAt = t0
        try JSONEncoder().encode(record).write(to: dir.appendingPathComponent("split-bolus.json"))
        let again = runner()
        XCTAssertFalse(again.isActive)
        XCTAssertEqual(again.committedUnits, 4, accuracy: 1e-9, "dans le doute, compté parti")
    }

    func testCatchUpDeadlineDoesNotSlideWithAddedSends() {
        var plan = SplitBolusPlan(kind: .duo, totalUnits: 6, start: t0)
        let deadline = plan.catchUpDeadline
        plan.markSent(index: 0, at: t0)
        let late = plan.sends[1].date.addingTimeInterval(20 * 60)
        _ = plan.capSend(index: 1, maxUnits: 1, now: late)
        XCTAssertEqual(plan.catchUpDeadline, deadline)
        plan.sends.append(SplitSend(date: late, units: 1, status: .pending, sentAt: nil))
        let after = deadline!.addingTimeInterval(1)
        XCTAssertEqual(plan.decision(index: plan.sends.count - 1, now: after, pumpReachable: true, minForecastMgdl: 120, glucoseDate: after),
                       .cancelRest(.catchUpExpired))
    }

    func testPlannedDosesAreGivenToLoopOnce() throws {
        let r = runner(); r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        XCTAssertEqual(r.plannedDoses(now: t0).map(\.units), [2, 2])
        r.observe(forecastMinMgdl: 120, glucoseDate: t0); r.tick(now: t0, environment: env(at: t0))
        let id = try XCTUnwrap(r.record?.inFlightSendID)
        XCTAssertNil(r.lastMomentRefusal(sendID: id, now: t0)); XCTAssertTrue(r.markCallStarted(sendID: id))
        XCTAssertEqual(r.plannedDoses(now: t0).map(\.units), [2], "l'envoi transmis est déjà compté par Loop")
        XCTAssertTrue(r.plannedDoses(now: t0.addingTimeInterval(3600)).allSatisfy { $0.date >= t0.addingTimeInterval(3600) })
    }

    /// (V104) Fichier illisible : copie de côté (octets d'origine), une note, et start() peut ensuite écrire.
    func testUnreadableFileIsCopiedAside() throws {
        let original = Data(#"{"format":"inconnu"}"#.utf8)
        let file = dir.appendingPathComponent("split-bolus.json")
        try original.write(to: file)
        let r = runner()
        XCTAssertNil(r.record)
        XCTAssertEqual(r.takeFaultNotes().count, 1)
        XCTAssertTrue(r.takeFaultNotes().isEmpty, "une seule fois")
        XCTAssertEqual(try Data(contentsOf: file), original, "copié, jamais déplacé")
        XCTAssertNotNil(r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0))
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("split-bolus.illisible-") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(try XCTUnwrap(copies.first))), original)
        XCTAssertTrue(runner().takeFaultNotes().isEmpty, "un fichier lisible ne laisse ni note ni copie")
    }
}
