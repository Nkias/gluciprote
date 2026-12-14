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
        XCTAssertEqual(SplitBolusBannerView.progressText(rec), "Bolus carré en cours : 0,10 U envoyées sur 1,00 U")
        let c = SplitBolusBannerView.confirmationText(rec)
        XCTAssertEqual(c.title, "Interrompre le bolus carré ?")
        XCTAssertEqual(c.message, "Les 0,90 U restantes ne seront pas envoyées. Un envoi déjà transmis à la pompe peut encore se terminer.")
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

    func testBannerConfirmationMentionsSendAlreadyTransmitted() {
        let r = runner(); let b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, glucose: t0))
        XCTAssertTrue(SplitBolusBannerView.confirmationText(r.record!).message.contains("déjà transmis à la pompe"))
    }
}
