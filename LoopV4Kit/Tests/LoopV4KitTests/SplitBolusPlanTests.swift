import XCTest
@testable import LoopV4Kit

final class SplitBolusPlanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func min(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
    private func gaps(_ p: SplitBolusPlan) -> [Double] {
        zip(p.sends, p.sends.dropFirst()).map { $1.date.timeIntervalSince($0.date) / 60 }
    }
    private func sum(_ p: SplitBolusPlan) -> Double { (p.sends.reduce(0) { $0 + $1.units } * 100).rounded() / 100 }

    func testDuo6U() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 6, start: t0)
        XCTAssertEqual(p.sends.map(\.units), [3, 3])
        XCTAssertEqual(gaps(p), [30])
    }
    func testDuoTinyDoseSingleSend() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 0.05, start: t0)
        XCTAssertEqual(p.sends.map(\.units), [0.05])
    }
    func testDuoOddDoseRestOnLast() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 0.15, start: t0)
        XCTAssertEqual(p.sends.map(\.units), [0.05, 0.10])
        XCTAssertEqual(sum(p), 0.15)
    }
    func testDuoCustomInterval() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 4, start: t0, settings: SplitBolusSettings(duoIntervalMinutes: 45))
        XCTAssertEqual(gaps(p), [45])
    }
    func testSquare4UOver90Min() {
        let p = SplitBolusPlan(kind: .square, totalUnits: 4, durationMinutes: 90, start: t0)
        XCTAssertEqual(p.sends.count, 13)
        XCTAssertTrue(gaps(p).allSatisfy { $0 == 7 })
        XCTAssertEqual(sum(p), 4.00)
        XCTAssertTrue(p.sends.allSatisfy { $0.units >= 0.05 })
    }
    func testSquare6UOver150MinEvery15() {
        let p = SplitBolusPlan(kind: .square, totalUnits: 6, durationMinutes: 150, start: t0)
        XCTAssertEqual(p.sends.count, 10)
        XCTAssertTrue(gaps(p).allSatisfy { $0 == 15 })
        XCTAssertEqual(sum(p), 6.00)
    }
    func testSquareTinyDoseReducesSends() {
        let p = SplitBolusPlan(kind: .square, totalUnits: 0.3, durationMinutes: 90, start: t0)
        XCTAssertEqual(p.sends.count, 6)
        XCTAssertEqual(sum(p), 0.3)
        XCTAssertTrue(p.sends.allSatisfy { $0.units >= 0.05 })
    }
    func testSquareCustomRulesAndDurationClamp() {
        let s = SplitBolusSettings(squareRules: [SquareRule(minMinutes: 60, maxMinutes: 180, intervalMinutes: 20)])
        let p = SplitBolusPlan(kind: .square, totalUnits: 3, durationMinutes: 500, start: t0, settings: s)
        XCTAssertEqual(p.sends.count, 9)   // durée bornée à 180 min
        XCTAssertEqual(gaps(p).first, 20)
    }
    func testZeroDoseEmpty() {
        XCTAssertTrue(SplitBolusPlan(kind: .duo, totalUnits: 0.02, start: t0).sends.isEmpty)
    }
    func testLateMiddleSendIsPostponedLastSendIsCaughtUp() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 6, start: t0)
        // Premier envoi très en retard : reporté sur le suivant.
        let now = min(31)
        XCTAssertEqual(p.decision(index: 0, now: now, pumpReachable: true, minForecastMgdl: 100, glucoseDate: now), .skip(.late))
        // Dernier envoi : rattrapable pendant 30 min, puis annulation du reste.
        let near = min(30 + 20)
        XCTAssertEqual(p.decision(index: 1, now: near, pumpReachable: true, minForecastMgdl: 100, glucoseDate: near), .send)
        let far = min(30 + 31)
        XCTAssertEqual(p.decision(index: 1, now: far, pumpReachable: true, minForecastMgdl: 100, glucoseDate: far), .cancelRest(.catchUpExpired))
    }
    func testPostponeMovesUnitsToNextAndKeepsTotal() {
        var p = SplitBolusPlan(kind: .square, totalUnits: 4, durationMinutes: 90, start: t0)
        let before = sum(p)
        XCTAssertTrue(p.postpone(index: 0))
        XCTAssertEqual(p.sends[0].status, .deferred)
        XCTAssertEqual(p.sends[0].units, 0)
        XCTAssertEqual(p.remainingPlannedUnits, 4.0, accuracy: 1e-9)
        XCTAssertEqual(sum(p), before, accuracy: 1e-9)
        // enchaînement : l'envoi 1 reporte à son tour sur le 2 (3 parts sur un seul envoi)
        XCTAssertTrue(p.postpone(index: 1))
        XCTAssertEqual(p.sends[2].units, 3 * 4.0 / 13, accuracy: 0.06)
        XCTAssertEqual(sum(p), before, accuracy: 1e-9)
    }
    func testPostponeLastSendStaysPending() {
        var p = SplitBolusPlan(kind: .duo, totalUnits: 4, start: t0)
        p.markSent(index: 0, at: t0)
        XCTAssertFalse(p.postpone(index: 1))
        XCTAssertEqual(p.sends[1].status, .pending)
        XCTAssertEqual(p.sends[1].units, 2, accuracy: 1e-9)
    }
    func testCapSendMovesSurplusToNextOrNewSend() {
        var p = SplitBolusPlan(kind: .duo, totalUnits: 8, start: t0)   // 4 + 4
        XCTAssertEqual(p.capSend(index: 0, maxUnits: 3, now: t0), 3, accuracy: 1e-9)
        XCTAssertEqual(p.sends[1].units, 5, accuracy: 1e-9)
        p.markSent(index: 0, at: t0)
        // dernier envoi : le surplus devient un nouvel envoi un intervalle plus tard
        XCTAssertEqual(p.capSend(index: 1, maxUnits: 3, now: min(30)), 3, accuracy: 1e-9)
        XCTAssertEqual(p.sends.count, 3)
        XCTAssertEqual(p.sends[2].units, 2, accuracy: 1e-9)
        XCTAssertEqual(p.sends[2].date, min(60))
        XCTAssertEqual(p.sentUnits + p.remainingPlannedUnits, 8, accuracy: 1e-9)
    }
    func testCatchUpBoundIsThirtyMinutesWhateverTheInterval() {
        var settings = SplitBolusSettings(); settings.duoIntervalMinutes = 180
        var p = SplitBolusPlan(kind: .duo, totalUnits: 4, start: t0, settings: settings)
        p.markSent(index: 0, at: t0)
        let at = p.sends[1].date
        XCTAssertEqual(p.decision(index: 1, now: at.addingTimeInterval(30 * 60), pumpReachable: true, minForecastMgdl: 100, glucoseDate: at.addingTimeInterval(30 * 60)), .send)
        XCTAssertEqual(p.decision(index: 1, now: at.addingTimeInterval(30 * 60 + 1), pumpReachable: true, minForecastMgdl: 100, glucoseDate: at.addingTimeInterval(30 * 60)), .cancelRest(.catchUpExpired))
    }
    func testCapSendCreatesNoSlotBeyondCatchUpBound() {
        var settings = SplitBolusSettings(); settings.duoIntervalMinutes = 180
        var p = SplitBolusPlan(kind: .duo, totalUnits: 8, start: t0, settings: settings)   // 4 + 4 à 0 et 180 min
        p.markSent(index: 0, at: t0)
        XCTAssertEqual(p.capSend(index: 1, maxUnits: 3, now: t0.addingTimeInterval(180 * 60)), 3, accuracy: 1e-9)
        XCTAssertEqual(p.sends.count, 2, "pas de créneau 180 min plus tard : au-delà de la borne de 30 min")
        XCTAssertLessThan(p.sentUnits + p.remainingPlannedUnits, 8)
    }
    func testNoRenamedWordsInKindLabels() {
        XCTAssertEqual(SplitBolusKind.duo.rawValue, "duo")
        XCTAssertEqual(SplitBolusKind.square.rawValue, "square")
        XCTAssertEqual(SplitBolusKind.duo.label, "bolus duo")
        XCTAssertEqual(SplitBolusKind.square.label, "bolus carré")
    }
    func testPumpUnreachableSkips() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 6, start: t0)
        XCTAssertEqual(p.decision(index: 0, now: min(1), pumpReachable: false, minForecastMgdl: 100, glucoseDate: min(0)), .skip(.pumpUnreachable))
    }
    func testNeverTwoSendsAtOnce() {
        var p = SplitBolusPlan(kind: .square, totalUnits: 4, durationMinutes: 90, start: t0)
        p.markSent(index: 0, at: min(0))
        let late = min(13.9)   // l'envoi 1 (prévu à 7 min) part très en retard
        XCTAssertEqual(p.nextDueIndex(now: late), 1)
        p.markSent(index: 1, at: late)
        let now = min(14.1)    // l'envoi 2 est dû, mais le dernier envoi réel est trop proche
        XCTAssertEqual(p.decision(index: 2, now: now, pumpReachable: true, minForecastMgdl: 100, glucoseDate: now), .skip(.tooCloseToLastSend))
    }
    func testForecast69Cancels() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 6, start: t0)
        XCTAssertEqual(p.decision(index: 0, now: min(1), pumpReachable: true, minForecastMgdl: 69, glucoseDate: min(0)), .cancelRest(.forecastBelowFloor))
        XCTAssertEqual(p.decision(index: 0, now: min(1), pumpReachable: true, minForecastMgdl: 70, glucoseDate: min(0)), .send)
    }
    func testGlucoseUnknownOrStaleCancels() {
        let p = SplitBolusPlan(kind: .duo, totalUnits: 6, start: t0)
        XCTAssertEqual(p.decision(index: 0, now: min(1), pumpReachable: true, minForecastMgdl: 100, glucoseDate: nil), .cancelRest(.glucoseUnknown))
        XCTAssertEqual(p.decision(index: 0, now: min(20), pumpReachable: true, minForecastMgdl: 100, glucoseDate: min(0)), .cancelRest(.glucoseStale))
    }
    func testRemainingPlannedInTheMiddle() {
        var p = SplitBolusPlan(kind: .square, totalUnits: 4, durationMinutes: 90, start: t0)
        XCTAssertEqual(p.remainingPlannedUnits, 4.00, accuracy: 1e-9)
        for i in 0..<5 { p.markSent(index: i, at: min(Double(i * 7))) }
        let sent = p.sends[0..<5].reduce(0) { $0 + $1.units }
        XCTAssertEqual(p.remainingPlannedUnits, 4.0 - sent, accuracy: 1e-9)
        p.cancelManually()
        XCTAssertEqual(p.remainingPlannedUnits, 0)
        XCTAssertTrue(p.isFinished)
    }
    func testEmptyJSONDecodesDefaults() throws {
        let s = try JSONDecoder().decode(SplitBolusSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s, SplitBolusSettings())
        XCTAssertEqual(s.duoIntervalMinutes, 30)
    }

    /// V104 : carré de 45 min ; 80 pas en 7 envois = six de 0,55 U puis 0,70 U.
    func testSquare45Minutes() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = SplitBolusPlan(kind: .square, totalUnits: 4, durationMinutes: 45, start: start)
        XCTAssertEqual(plan.sends.map { Int($0.date.timeIntervalSince(start) / 60) }, [0, 7, 14, 21, 28, 35, 42])
        for (send, units) in zip(plan.sends, [0.55, 0.55, 0.55, 0.55, 0.55, 0.55, 0.70]) {
            XCTAssertEqual(send.units, units, accuracy: 1e-9)
        }
        XCTAssertEqual(plan.sends.reduce(0) { $0 + $1.units }, 4, accuracy: 1e-9)
        XCTAssertEqual(SplitBolusPlan(kind: .square, totalUnits: 4, durationMinutes: 30, start: start), plan)
    }
}
