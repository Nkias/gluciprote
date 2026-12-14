import XCTest
@testable import LoopV4Kit

final class PumpCheckPolicyTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Paris")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func bolus(loop: Double, pump: Double, at start: Date, programmed: Double? = nil) -> PumpCheckDiscrepancy {
        PumpCheckDiscrepancy(id: "p12-s5", kind: .bolus, direction: pump > loop ? .more : .less, start: start,
                             loopUnits: loop, pumpUnits: pump, programmedUnits: programmed, loopDoseID: "b1", patchId: 12,
                             sequence: 5)
    }

    private func basalStop(minutes: Double, at start: Date) -> PumpCheckDiscrepancy {
        PumpCheckDiscrepancy(id: "p12-s10-stop", kind: .basalStopped, direction: .less, start: start,
                             end: start.addingTimeInterval(minutes * 60), loopUnits: 0.75, pumpUnits: 0, patchId: 12,
                             sequence: 10)
    }

    func testObservationSevenDays() {
        let started = date(1, 10)
        let during = PumpCheckPolicy.phase(startedAt: started, now: date(7, 12), currentPatch: 12, matchedPatches: [12])
        XCTAssertEqual(during, .observation(until: date(8, 10)))
        XCTAssertEqual(during.label, "Observation jusqu'au 8 décembre")
        let after = PumpCheckPolicy.phase(startedAt: started, now: date(8, 12), currentPatch: 12, matchedPatches: [12])
        XCTAssertEqual(after, .active)
        XCTAssertEqual(after.label, "Correction active")
        XCTAssertEqual(PumpCheckPhase.observationDays, 7)
    }

    func testObservationLabelOnThirteenth() {
        let phase = PumpCheckPolicy.phase(startedAt: date(6, 9), now: date(7, 9), currentPatch: nil, matchedPatches: [])
        XCTAssertEqual(phase.label, "Observation jusqu'au 13 décembre")
    }

    func testNoStartMeansObservationFromNow() {
        let now = date(2, 9)
        XCTAssertEqual(PumpCheckPolicy.phase(startedAt: nil, now: now, currentPatch: 12, matchedPatches: [12]),
                       .observation(until: date(9, 9)))
    }

    func testWaitingForMatchOnNewPatch() {
        let phase = PumpCheckPolicy.phase(startedAt: date(1, 10), now: date(9, 12), currentPatch: 12, matchedPatches: [11])
        XCTAssertEqual(phase, .waitingForMatch)
        XCTAssertEqual(phase.label, "Correction en attente : aucune concordance encore sur ce patch")
        XCTAssertEqual(PumpCheckPolicy.phase(startedAt: date(1, 10), now: date(9, 12), currentPatch: nil, matchedPatches: [11]),
                       .waitingForMatch)
    }

    func testMoreIsCorrectedWhenActive() {
        let d = bolus(loop: 2.5, pump: 4, at: date(9, 12, 30))
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: date(9, 12, 35), timeZone: tz)
        XCTAssertEqual(action, .correctNow)
        XCTAssertEqual(notice.text, "La pompe a délivré 4 U à 12 h 30, Loop comptait 2,5 U. Insuline active corrigée.")
        XCTAssertEqual(notice.deliverAt, date(9, 12, 35))
        XCTAssertFalse(notice.asksConfirmation)
    }

    func testLessAsksConfirmation() {
        let d = bolus(loop: 4, pump: 2.5, at: date(9, 12, 30), programmed: 4)
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: date(9, 12, 35), timeZone: tz)
        XCTAssertEqual(action, .askConfirmation)
        XCTAssertEqual(notice.text, "Bolus de 12 h 30 : la pompe indique 2,5 U au lieu de 4 U. Corriger l'insuline active ?")
        XCTAssertTrue(notice.asksConfirmation)
    }

    func testObservationTextSuffix() {
        let more = bolus(loop: 2.5, pump: 4, at: date(9, 12, 30))
        XCTAssertEqual(PumpCheckPolicy.text(more, observation: true, timeZone: tz),
                       "La pompe a délivré 4 U à 12 h 30, Loop comptait 2,5 U. (observation, rien n'est corrigé)")
        let less = bolus(loop: 4, pump: 2.5, at: date(9, 12, 30))
        XCTAssertEqual(PumpCheckPolicy.text(less, observation: true, timeZone: tz),
                       "Bolus de 12 h 30 : la pompe indique 2,5 U au lieu de 4 U. (observation, rien n'est corrigé)")
        let (action, notice) = PumpCheckPolicy.decide(more, phase: .observation(until: date(13, 9)), clockSkewed: false,
                                                      now: date(9, 12, 35), timeZone: tz)
        XCTAssertEqual(action, .observeOnly)
        XCTAssertTrue(notice.text.hasSuffix("(observation, rien n'est corrigé)"))
        XCTAssertFalse(notice.asksConfirmation)
    }

    func testBasalTexts() {
        let more = PumpCheckDiscrepancy(id: "x", kind: .basal, direction: .more, start: date(9, 14), end: date(9, 15),
                                        loopUnits: 0.6, pumpUnits: 1.2, patchId: 12, sequence: 8)
        XCTAssertEqual(PumpCheckPolicy.text(more, observation: false, timeZone: tz),
                       "La pompe a délivré 1,2 U de basale de 14 h à 15 h, Loop comptait 0,6 U. Insuline active corrigée.")
        let less = PumpCheckDiscrepancy(id: "y", kind: .basal, direction: .less, start: date(9, 14), end: date(9, 15),
                                        loopUnits: 0.9, pumpUnits: 0.3, patchId: 12, sequence: 8)
        XCTAssertEqual(PumpCheckPolicy.text(less, observation: false, timeZone: tz),
                       "Basale de 14 h à 15 h : la pompe indique 0,3 U au lieu de 0,9 U. Corriger l'insuline active ?")
        let stop = basalStop(minutes: 45, at: date(9, 2, 10))
        XCTAssertEqual(PumpCheckPolicy.text(stop, observation: false, timeZone: tz),
                       "La pompe a arrêté la basale de 2 h 10 à 2 h 55 sans que Loop le sache. Corriger l'insuline active ?")
    }

    func testClockSkewObservesOnly() {
        let d = bolus(loop: 2.5, pump: 4, at: date(9, 12, 30))
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: true, now: date(9, 12, 35), timeZone: tz)
        XCTAssertEqual(action, .observeOnly)
        XCTAssertFalse(notice.asksConfirmation)
        XCTAssertTrue(notice.text.hasSuffix("(observation, rien n'est corrigé)"))
    }

    func testClockText() {
        XCTAssertEqual(PumpCheckPolicy.clockText(offset: 180),
                       "Horloge de la pompe décalée de 3 min par rapport à l'iPhone. Rien n'est corrigé tant que l'écart dépasse 2 min.")
        XCTAssertEqual(PumpCheckPolicy.clockText(offset: -180),
                       "Horloge de la pompe décalée de 3 min par rapport à l'iPhone. Rien n'est corrigé tant que l'écart dépasse 2 min.")
    }

    func testNightMoreSmallWaitsUntilSix() {
        let now = date(9, 2, 0)
        let d = bolus(loop: 2.0, pump: 2.3, at: date(9, 1, 50))
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: now, timeZone: tz)
        XCTAssertEqual(action, .correctNow)
        XCTAssertEqual(notice.deliverAt, date(9, 6, 0))
    }

    func testNightMoreLargeNotifiesNow() {
        let now = date(9, 2, 0)
        let d = bolus(loop: 2.0, pump: 2.5, at: date(9, 1, 50))
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: now, timeZone: tz)
        XCTAssertEqual(action, .correctNow)
        XCTAssertEqual(notice.deliverAt, now)
        XCTAssertEqual(PumpCheckPolicy.nightAlertUnits, 0.5)
    }

    func testNightLessWaitsUntilSix() {
        let now = date(9, 3, 0)
        let d = bolus(loop: 4, pump: 2.5, at: date(9, 2, 50))
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: now, timeZone: tz)
        XCTAssertEqual(action, .askConfirmation)
        XCTAssertEqual(notice.deliverAt, date(9, 6, 0))
    }

    func testNightStopOver30MinNotifiesNow() {
        let now = date(9, 3, 0)
        let long = PumpCheckPolicy.decide(basalStop(minutes: 45, at: date(9, 2, 10)), phase: .active, clockSkewed: false,
                                          now: now, timeZone: tz)
        XCTAssertEqual(long.0, .askConfirmation)
        XCTAssertEqual(long.1.deliverAt, now)
        let short = PumpCheckPolicy.decide(basalStop(minutes: 20, at: date(9, 2, 10)), phase: .active, clockSkewed: false,
                                           now: now, timeZone: tz)
        XCTAssertEqual(short.1.deliverAt, date(9, 6, 0))
        XCTAssertEqual(PumpCheckPolicy.nightStopMinutes, 30)
    }

    func testConfirmedAtNightAppliesAtSix() {
        XCTAssertEqual(PumpCheckPolicy.applyAt(confirmedAt: date(9, 2, 30), timeZone: tz), date(9, 6, 0))
        XCTAssertEqual(PumpCheckPolicy.applyAt(confirmedAt: date(9, 5, 59), timeZone: tz), date(9, 6, 0))
        XCTAssertEqual(PumpCheckPolicy.applyAt(confirmedAt: date(9, 6, 0), timeZone: tz), date(9, 6, 0))
        XCTAssertEqual(PumpCheckPolicy.applyAt(confirmedAt: date(9, 14, 5), timeZone: tz), date(9, 14, 5))
    }

    func testFailureAlerts() {
        let now = date(9, 14, 0)
        XCTAssertEqual(PumpCheckPolicy.failureText(consecutiveFailures: 3, lastSuccess: now, pilotingSince: nil, now: now),
                       "Historique de la pompe illisible (3 échecs de suite). La vérification ne se fait plus.")
        XCTAssertNil(PumpCheckPolicy.failureText(consecutiveFailures: 2, lastSuccess: now, pilotingSince: nil, now: now))
        XCTAssertEqual(PumpCheckPolicy.failureText(consecutiveFailures: 0, lastSuccess: date(9, 11, 59), pilotingSince: nil, now: now),
                       "Historique de la pompe non lu depuis 2 h. La vérification ne se fait plus.")
        XCTAssertNil(PumpCheckPolicy.failureText(consecutiveFailures: 0, lastSuccess: date(9, 12, 1), pilotingSince: nil, now: now))
        // Sans lecture réussie : le début du pilotage sert de repère.
        XCTAssertNotNil(PumpCheckPolicy.failureText(consecutiveFailures: 0, lastSuccess: nil, pilotingSince: date(9, 8), now: now))
        XCTAssertNil(PumpCheckPolicy.failureText(consecutiveFailures: 0, lastSuccess: nil, pilotingSince: nil, now: now))
    }
}
