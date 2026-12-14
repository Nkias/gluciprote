import XCTest
@testable import LoopV4Kit

final class ExtendedBolusPlanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testMixedSplitKeepsTotal() throws {
        let plan = try XCTUnwrap(ExtendedBolusPlan(start: t0, totalUnits: 10, immediateShare: 0.4, minutes: 120))
        XCTAssertEqual(plan.immediateUnits, 4, accuracy: 1e-9)
        XCTAssertEqual(plan.extendedUnits, 6, accuracy: 1e-9)
        XCTAssertEqual(plan.totalUnits, 10, accuracy: 1e-9)
    }

    func testRoundingToPumpStepKeepsTotal() throws {
        let plan = try XCTUnwrap(ExtendedBolusPlan(start: t0, totalUnits: 3.33, immediateShare: 0.5, minutes: 60))
        XCTAssertEqual(plan.totalUnits, 3.35, accuracy: 1e-9)
        XCTAssertEqual(plan.immediateUnits.truncatingRemainder(dividingBy: 0.05) < 1e-9
            || abs(plan.immediateUnits.truncatingRemainder(dividingBy: 0.05) - 0.05) < 1e-9, true)
    }

    func testInvalidInputsRefused() {
        XCTAssertNil(ExtendedBolusPlan(start: t0, totalUnits: 0, immediateShare: 0, minutes: 60))
        XCTAssertNil(ExtendedBolusPlan(start: t0, totalUnits: .nan, immediateShare: 0, minutes: 60))
        XCTAssertNil(ExtendedBolusPlan(start: t0, totalUnits: 5, immediateShare: 1, minutes: 60))
        XCTAssertNil(ExtendedBolusPlan(start: t0, totalUnits: 5, immediateShare: -0.1, minutes: 60))
        XCTAssertNil(ExtendedBolusPlan(start: t0, totalUnits: 5, immediateShare: 0, minutes: 10))
        XCTAssertNil(ExtendedBolusPlan(start: t0, totalUnits: 5, immediateShare: 0, minutes: 9999))
    }

    func testDeliveredAndUndeliveredOverTime() throws {
        let plan = try XCTUnwrap(ExtendedBolusPlan(start: t0, totalUnits: 10, immediateShare: 0.4, minutes: 120))
        XCTAssertEqual(plan.deliveredUnits(at: t0.addingTimeInterval(-60)), 0)
        XCTAssertEqual(plan.undeliveredUnits(at: t0), 6, accuracy: 1e-9)
        XCTAssertEqual(plan.deliveredUnits(at: t0.addingTimeInterval(3600)), 7, accuracy: 1e-9)
        XCTAssertEqual(plan.undeliveredUnits(at: t0.addingTimeInterval(3600)), 3, accuracy: 1e-9)
        XCTAssertEqual(plan.undeliveredUnits(at: t0.addingTimeInterval(99_999)), 0)
    }

    func testPureSquareHasNothingImmediate() throws {
        let plan = try XCTUnwrap(ExtendedBolusPlan(start: t0, totalUnits: 6, immediateShare: 0, minutes: 180))
        XCTAssertEqual(plan.deliveredUnits(at: t0), 0)
        XCTAssertEqual(plan.slices().count, 36)
    }

    func testSlicesSumToTotalAndStayOrdered() throws {
        let plan = try XCTUnwrap(ExtendedBolusPlan(start: t0, totalUnits: 7.35, immediateShare: 0.3, minutes: 100))
        let slices = plan.slices()
        XCTAssertEqual(slices.map(\.units).reduce(0, +), plan.totalUnits, accuracy: 1e-9)
        XCTAssertEqual(slices.map(\.date), slices.map(\.date).sorted())
        XCTAssertTrue(slices.allSatisfy { $0.units >= 0 && $0.date <= plan.end })
    }

    func testCancelKeepsOnlyDelivered() throws {
        let plan = try XCTUnwrap(ExtendedBolusPlan(start: t0, totalUnits: 10, immediateShare: 0.4, minutes: 120))
        XCTAssertEqual(plan.delivered(whenCancelledAt: t0.addingTimeInterval(1800)), 5.5, accuracy: 1e-9)
    }
}
