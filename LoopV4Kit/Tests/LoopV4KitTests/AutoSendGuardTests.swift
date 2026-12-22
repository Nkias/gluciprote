import XCTest
@testable import LoopV4Kit

/// Relecture de dernière seconde, réservation unique, dates futures, journal illisible (relecture R7, 06/12/2026).
final class AutoSendGuardTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    private func recheck(mode: LoopMode = .closed, correction: Bool = true, piloted: Bool = true, age: TimeInterval? = 30,
                         now: Date) -> ClosedCorrectionPolicy.Withheld? {
        AutoSendRecheck.refusal(mode: mode, isCorrection: correction, pumpPiloted: piloted, glucoseAge: age, now: now,
                                timeZone: paris)
    }

    func testAllowedWhenNothingChanged() {
        XCTAssertNil(recheck(now: date(6, 15, 0)))
    }

    /// Décision à 23 h 59, exécution à 0 h 00 : rien ne part.
    func testDecisionAt2359ExecutedAtMidnightSendsNothing() {
        XCTAssertNil(recheck(now: date(6, 23, 59)))
        XCTAssertEqual(recheck(now: date(7, 0, 0)), .night)
        XCTAssertEqual(ClosedCorrectionPolicy.Withheld.night.message,
                       "Aucune insuline envoyée : la nuit, rien ne part seul. Tu peux faire un bolus.")
    }

    /// Passage en semi-fermée (ou ouverte) entre la décision et l'envoi : rien ne part.
    func testModeChangedBetweenDecisionAndSend() {
        XCTAssertEqual(recheck(mode: .semiClosed, now: date(6, 15, 0)), .modeChanged)
        XCTAssertEqual(recheck(mode: .open, now: date(6, 15, 0)), .modeChanged)
        XCTAssertEqual(recheck(mode: .open, correction: false, now: date(6, 15, 0)), .modeChanged)
    }

    func testPumpNoLongerPilotedOrSensorStale() {
        XCTAssertEqual(recheck(piloted: false, now: date(6, 15, 0)), .notPiloted)
        XCTAssertEqual(recheck(age: 400, now: date(6, 15, 0)), .sensorStale)
        XCTAssertEqual(recheck(age: nil, now: date(6, 15, 0)), .sensorStale)
    }

    /// V103 : un bolus duo ou carré, décidé avec Face ID, part dans tous les modes ; pompe et capteur restent contrôlés.
    func testPlannedUserDoseLeavesInEveryMode() {
        func why(_ mode: LoopMode, piloted: Bool = true, age: TimeInterval = 60, planned: Bool = true) -> ClosedCorrectionPolicy.Withheld? {
            AutoSendRecheck.refusal(mode: mode, isCorrection: true, pumpPiloted: piloted, glucoseAge: age, now: date(6, 2, 0, 0),
                                    timeZone: paris, userDecision: true, plannedUserDose: planned)
        }
        for mode in LoopMode.allCases { XCTAssertNil(why(mode), "\(mode)") }
        XCTAssertEqual(why(.semiClosed, planned: false), .modeChanged)
        XCTAssertEqual(why(.open, piloted: false), .notPiloted)
        XCTAssertEqual(why(.open, age: 3600), .sensorStale)
    }

    func testReservationIsExclusiveAndExpires() {
        let reservation = AutoSendReservation()
        XCTAssertNotNil(reservation.acquire(uptime: 1000))
        XCTAssertNil(reservation.acquire(uptime: 1001), "deuxième demande : rien ne part")
        XCTAssertTrue(reservation.isHeld(uptime: 1002))
        XCTAssertNil(reservation.acquire(uptime: 1000 + AutoSendReservation.timeout - 1))
        XCTAssertNotNil(reservation.acquire(uptime: 1000 + AutoSendReservation.timeout + 1), "délai de sécurité")
    }

    /// A expire, B acquiert : A ne peut plus envoyer ni libérer la réservation de B.
    func testExpiredOwnerCannotSendNorReleaseOthers() {
        let reservation = AutoSendReservation()
        let a = reservation.acquire(uptime: 1000)!
        let later = 1000 + AutoSendReservation.timeout + 5
        let b = reservation.acquire(uptime: later)!
        XCTAssertNotEqual(a, b)
        XCTAssertFalse(reservation.holds(a, uptime: later))
        XCTAssertEqual(AutoSendRecheck.lastMoment(reservation: reservation, token: a, mode: .closed, isCorrection: true,
                                                  pumpPiloted: true, glucoseAge: 10, now: date(6, 15, 0), timeZone: paris,
                                                  uptime: later), .reservationExpired)
        reservation.release(a)   // le finish de A
        XCTAssertTrue(reservation.holds(b, uptime: later + 1), "la réservation de B est intacte")
        XCTAssertNil(reservation.acquire(uptime: later + 2))
        reservation.release(b)
        XCTAssertNotNil(reservation.acquire(uptime: later + 3))
    }

    /// Une horloge murale qui recule ne libère rien : seule l'horloge monotone compte (aucun `Date` dans l'API).
    func testWallClockGoingBackwardsFreesNothing() {
        let reservation = AutoSendReservation()
        let token = reservation.acquire()!
        XCTAssertNil(reservation.acquire(), "tant que le délai monotone n'est pas écoulé")
        XCTAssertTrue(reservation.holds(token))
        // Même avec un `now` de décision reculé de 2 jours, la réservation est toujours détenue.
        XCTAssertNil(AutoSendRecheck.lastMoment(reservation: reservation, token: token, mode: .closed, isCorrection: true,
                                                pumpPiloted: true, glucoseAge: 10,
                                                now: date(4, 15, 0), timeZone: paris))
        XCTAssertTrue(reservation.holds(token))
    }

    /// Revérification APRÈS les rappels asynchrones : l'état lu au dernier moment fait foi, pas celui du début.
    func testLastMomentRecheckAfterAsyncCallbacks() {
        let reservation = AutoSendReservation()
        let token = reservation.acquire()!
        var mode = LoopMode.closed
        var clock = date(6, 23, 59, 58)
        let done = expectation(description: "rappels")
        // Deux sauts asynchrones simulés (comme `v4BolusRequestPending`), pendant lesquels le mode et l'heure changent.
        DispatchQueue.global().async {
            DispatchQueue.main.async {
                mode = .semiClosed
                clock = self.date(7, 0, 0, 1)
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(AutoSendRecheck.lastMoment(reservation: reservation, token: token, mode: mode, isCorrection: true,
                                                  pumpPiloted: true, glucoseAge: 10, now: clock, timeZone: paris),
                       .modeChanged)
        mode = .closed
        XCTAssertEqual(AutoSendRecheck.lastMoment(reservation: reservation, token: token, mode: mode, isCorrection: true,
                                                  pumpPiloted: true, glucoseAge: 10, now: clock, timeZone: paris), .night)
    }

    func testReservationConcurrentOnlyOneWins() {
        let reservation = AutoSendReservation()
        var winners = 0
        let counter = NSLock()
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            if reservation.acquire(uptime: 500) != nil { counter.lock(); winners += 1; counter.unlock() }
        }
        XCTAssertEqual(winners, 1)
    }

    private func decide(lastInjected: Date?, readable: Bool = true, now: Date) -> ClosedCorrectionPolicy.Decision {
        ClosedCorrectionPolicy.decide(mode: .closed, glucose: 223, predicted30: 230, correction: 2, inMealWindow: true,
                                      sensitivity: 20, insulinOnBoard: 1, lastInjected: lastInjected,
                                      injectionsReadable: readable, now: now, timeZone: paris)
    }

    /// Une date de bolus dans le futur (horloge) compte comme une dose récente.
    func testFutureInjectionDateBlocks() {
        let now = date(6, 15, 0)
        XCTAssertEqual(decide(lastInjected: now.addingTimeInterval(3600), now: now), .withheld(.recentCorrection(minutes: 0)))
        let future = InjectedBolus(date: now.addingTimeInterval(7200), units: 3, automatic: false)
        XCTAssertEqual(CorrectionPolicy.countedInjections([future], now: now).count, 1)
        let futureAuto = InjectedBolus(date: now.addingTimeInterval(7200), units: 1, automatic: true)
        XCTAssertEqual(CorrectionPolicy.countedInjections([futureAuto], now: now).count, 1)
    }

    func testUnreadableInsulinLogSendsNothing() {
        let now = date(6, 15, 0)
        XCTAssertEqual(decide(lastInjected: nil, readable: false, now: now), .withheld(.insulinLogUnreadable))
        XCTAssertEqual(decide(lastInjected: nil, readable: true, now: now), .send(units: 2))
        // Sous 190, la suggestion reste inchangée.
        let low = ClosedCorrectionPolicy.decide(mode: .closed, glucose: 150, predicted30: 150, correction: 2, inMealWindow: false,
                                                sensitivity: 20, insulinOnBoard: 1, lastInjected: nil,
                                                injectionsReadable: false, now: now, timeZone: paris)
        XCTAssertEqual(low, .suggest(.belowThreshold(glucose: 150)))
    }

    func testRefusalSentences() {
        XCTAssertEqual(ClosedCorrectionPolicy.Withheld.fromRefusal("Verrous : insuline active élevée.").message,
                       "Aucune insuline envoyée : l'insuline active dépasse 8 U.")
        XCTAssertEqual(ClosedCorrectionPolicy.Withheld.fromRefusal("22 U de bolus en 3 h : avec cette dose, le plafond de sécurité de 25 U serait dépassé.").message,
                       "Aucune insuline envoyée : le plafond de 25 U sur 3 h est atteint.")
    }
}
