import XCTest
@testable import LoopV4Kit

/// Aucun accès au matériel. Le destinataire fictif ne reçoit ni dose ni identifiant réel.
final class V100FiveReplayTests: XCTestCase {
    let paris = TimeZone(identifier: "Europe/Paris")!
    let noon = ISO8601DateFormatter().date(from: "2026-12-19T11:00:00Z")!

    private struct Sample {
        let revision: Int
        let value: Double?
        let age: TimeInterval?
    }
    private enum Verdict: Equatable { case revoked, unavailable, low, withheld, simulated }
    private final class Sink {
        var requests = 0
        var pending = false
        var confirmations = 0
        func record() { requests += 1 }
    }
    private func replay(_ a: Sample, _ b: Sample, sink: Sink, now: Date, uptime: Double = 102) throws -> Verdict {
        let reservation = AutoSendReservation()
        let token = try XCTUnwrap(reservation.acquire(uptime: 100))
        defer {
            reservation.release(token)
            XCTAssertFalse(reservation.isHeld(uptime: 103))
        }
        let initial = ClosedCorrectionPolicy.decide(mode: .closed, glucose: 210, predicted30: 250,
            correction: 1, inMealWindow: false, sensitivity: 40, insulinOnBoard: 0,
            lastInjected: nil, now: noon, timeZone: paris)
        guard case .send = initial else { XCTFail("Décision témoin absente"); return .withheld }
        defer { sink.pending = false }
        for sample in [a, b] {
            guard let g = sample.value, g.isFinite else { return .unavailable }
            guard g >= 100 else { return .low }
            guard sample.revision == 1, g == 210 else { return .revoked }
            guard AutoSendRecheck.lastMoment(reservation: reservation, token: token, mode: .closed,
                isCorrection: true, pumpPiloted: true, glucoseAge: sample.age, now: now,
                timeZone: paris, uptime: uptime) == nil else { return .withheld }
            sink.pending = true
        }
        sink.record()
        return .simulated
    }

    func testRecheckAtBothBoundaries() throws {
        let same = Sample(revision: 1, value: 210, age: 2)
        let changes: [(Sample,Verdict)] = [
            (Sample(revision: 2, value: 99.9, age: 0), .low),
            (Sample(revision: 2, value: 100, age: 0), .revoked),
            (Sample(revision: 2, value: 210, age: 0), .revoked),
            (Sample(revision: 1, value: 210, age: 301), .withheld),
            (Sample(revision: 1, value: 210, age: nil), .withheld),
            (Sample(revision: 2, value: nil, age: nil), .unavailable),
            (Sample(revision: 2, value: .nan, age: 0), .unavailable)]
        for (change, expected) in changes {
            for pair in [(change,same),(same,change)] {
                let sink = Sink()
                XCTAssertEqual(try replay(pair.0, pair.1, sink: sink, now: noon), expected)
                XCTAssertFalse(sink.pending)
                XCTAssertEqual(sink.requests, 0)
                XCTAssertEqual(sink.confirmations, 0)
            }
        }
        let control = Sink()
        XCTAssertEqual(try replay(same, same, sink: control, now: noon), .simulated)
        XCTAssertEqual(control.requests, 1)
        XCTAssertEqual(control.confirmations, 0)
        XCTAssertEqual(try replay(same, same, sink: control, now: noon, uptime: 401), .withheld)
        XCTAssertEqual(control.requests, 1)
    }

    func testParisNightAndSignedIOB() {
        for minute in [0, 60, 120, 180, 240, 300, 359] {
            let time = noon.addingTimeInterval(Double(720 + minute) * 60)
            for value in [110.0, 99, 101, 88, 85, 100, 99.9, 210] {
                for net in [-0.5, 0, 1] {
                    let result = ClosedCorrectionPolicy.decide(mode: .closed, glucose: value,
                        predicted30: 250, correction: 1, inMealWindow: false, sensitivity: 40,
                        insulinOnBoard: net, lastInjected: nil, now: time, timeZone: paris)
                    if case .send = result { XCTFail("Décision nocturne à la minute \\(minute)") }
                }
            }
        }
    }

    func testSignalLossAndReturn() {
        let t = noon.addingTimeInterval(13 * 3600)
        func series(_ values: [Double]) -> [GlucosePoint] {
            values.enumerated().map { index, value in
                GlucosePoint(date: t.addingTimeInterval(Double(index - values.count + 1) * 300), mgdl: value)
            }
        }
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: false, glucoseAge: nil))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 1260))
        XCTAssertFalse(SensorGuard.canResume(glucose: series([115]), now: t))
        XCTAssertFalse(SensorGuard.canResume(glucose: series([145, 72, 143]), now: t))
        XCTAssertTrue(SensorGuard.canResume(glucose: series([115, 116, 117]), now: t))
    }
}

extension V100FiveReplayTests {
    func testLongPauseFollowedByDeclaredResume() {
        let start = noon.addingTimeInterval(12 * 3600)
        let resume = start.addingTimeInterval(90 * 60)
        func event(_ date: Date, _ rate: Double) -> ProposalEvent {
            let item = TempBasalProposal(date: date, rate: rate, scheduled: 1, duration: 7200,
                glucose: 110, trend: "stable", pumpSimulated: true)
            return ProposalEvent(date: date, kind: .declared, proposal: item)
        }
        let result = DeclaredBasal.make(events: [event(start, 0), event(resume, 1)],
                                        since: start, now: resume.addingTimeInterval(60))
        XCTAssertEqual(result.map { $0.end }, [resume, resume.addingTimeInterval(60)])
        XCTAssertEqual(result.first?.netUnits, -1.5)
        XCTAssertEqual(result.last?.netUnits, 0)
    }
}
