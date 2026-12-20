import XCTest
@testable import LoopV4Kit

final class PumpReviewListTests: XCTestCase {
    func entry(_ id: String, _ status: PumpCheckEntry.Status, _ time: Double = 0) -> PumpCheckEntry {
        let date = Date(timeIntervalSince1970: time)
        let difference = PumpCheckDiscrepancy(id: id, kind: .bolus, direction: .more, start: date,
            loopUnits: 1, pumpUnits: 2, patchId: 12, sequence: 3)
        return PumpCheckEntry(discrepancy: difference, detectedAt: date, action: .observeOnly,
            status: status, noticeText: "Simulation", deliverAt: date)
    }
    func testFocusedNotificationPrecedesMoreRecentRequestWithoutDuplication() {
        let list = PumpReviewList([entry("a", .awaitingConfirmation), entry("b", .awaitingConfirmation, 30),
                                   entry("c", .declined)], focus: "a")
        XCTAssertEqual(list.priority?.id, "a")
        XCTAssertEqual(list.pending.map(\.id), ["b"])
        XCTAssertEqual(list.history.map(\.id), ["c"])
    }
    func testMissingTargetNeverSubstitutesAnotherRequest() {
        let list = PumpReviewList([entry("b", .awaitingConfirmation)], focus: "missing")
        XCTAssertNil(list.priority)
        XCTAssertEqual(list.pending.map(\.id), ["b"])
        XCTAssertFalse(PumpReviewList.canAnswer("missing", in: list.pending))
    }
    func testClosedOrChangedRequestCannotBeAnsweredAgain() {
        let open = entry("a", .awaitingConfirmation)
        XCTAssertTrue(PumpReviewList.canAnswer("a", in: [open]))
        for state in [PumpCheckEntry.Status.observed, .declined, .confirmed, .corrected, .undone] {
            let closed = entry("a", state)
            XCTAssertFalse(PumpReviewList.canAnswer("a", in: [closed]))
            XCTAssertFalse(PumpReviewList.canAnswer("a", in: [open, closed]))
        }
    }
    func testMenuShowsLatestFirstAndLeavesPendingOnReturn() {
        let rows = [entry("a", .awaitingConfirmation), entry("b", .awaitingConfirmation, 30)]
        XCTAssertEqual(PumpReviewList(rows, focus: nil).pending.map(\.id), ["b","a"])
        XCTAssertEqual(PumpReviewList(rows, focus: "a").priority?.status, .awaitingConfirmation)
    }
}
