import XCTest
@testable import LoopV4Kit

/// v94 : basales temporaires validées par l'utilisateur en mode PDM, comptées comme écart au programme.
final class DeclaredBasalTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private func proposal(_ minutes: Double, rate: Double, simulated: Bool = true, duration: Double = 30) -> TempBasalProposal {
        TempBasalProposal(date: at(minutes), rate: rate, scheduled: 0.8, duration: duration * 60, glucose: 110,
                          trend: "stable", pumpSimulated: simulated)
    }

    func testDeclaredCutCountsAsLessInsulin() {
        let events = [ProposalEvent(date: at(0), kind: .proposed, proposal: proposal(0, rate: 0)),
                      ProposalEvent(date: at(1), kind: .declared, proposal: proposal(0, rate: 0))]
        let result = DeclaredBasal.make(events: events, since: at(-60), now: at(120))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].end, at(31))
        XCTAssertEqual(result[0].netUnits, -0.4, accuracy: 1e-9, "0,8 U/h coupée 30 min")
    }

    func testOnlyDeclaredEventsOfSimulatedPump() {
        let events = [ProposalEvent(date: at(0), kind: .applied, proposal: proposal(0, rate: 0, simulated: false)),
                      ProposalEvent(date: at(5), kind: .refused, proposal: proposal(5, rate: 0)),
                      ProposalEvent(date: at(9), kind: .proposed, proposal: proposal(9, rate: 0))]
        XCTAssertTrue(DeclaredBasal.make(events: events, since: at(-60), now: at(120)).isEmpty)
    }

    func testNextDeclarationReplacesAndRunningStopsAtNow() {
        let events = [ProposalEvent(date: at(0), kind: .declared, proposal: proposal(0, rate: 0)),
                      ProposalEvent(date: at(10), kind: .declared, proposal: proposal(10, rate: 1.6))]
        let result = DeclaredBasal.make(events: events, since: at(-60), now: at(20))
        XCTAssertEqual(result.map(\.end), [at(10), at(20)])
        XCTAssertEqual(result[1].netUnits, 0.8 * 10 / 60, accuracy: 1e-9)
    }

    func testInvalidValuesIgnored() {
        let events = [ProposalEvent(date: at(0), kind: .declared, proposal: proposal(0, rate: .nan)),
                      ProposalEvent(date: at(40), kind: .declared, proposal: proposal(40, rate: 0.2, duration: 0))]
        XCTAssertTrue(DeclaredBasal.make(events: events, since: at(-60), now: at(120)).isEmpty)
    }
}
