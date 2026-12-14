import XCTest
@testable import LoopV4Kit

final class PumpCheckTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_000_000)
    private var covered: Date { t0.addingTimeInterval(86_400) }

    private func bolusRecord(patch: Int = 12, seq: Int = 5, at offset: TimeInterval, programmed: Double, delivered: Double,
                             extended: Double = 0, clockOffset: Double? = nil) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 1, readAt: t0.addingTimeInterval(3_600), clockOffset: clockOffset,
                   bolus: PumpBolus(start: t0.addingTimeInterval(offset), bolusType: 1, wizard: false, cause: 0,
                                    programmed: programmed, delivered: delivered, extendedProgrammed: 0,
                                    extendedMinutes: 0, extendedDelivered: extended))
    }

    private func basalRecord(patch: Int = 12, seq: Int, from: TimeInterval, to: TimeInterval, reason: Int = 0,
                             delivered: Double, clockOffset: Double? = nil) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 2, readAt: t0.addingTimeInterval(7_200), clockOffset: clockOffset,
                   basal: PumpBasalSegment(start: t0.addingTimeInterval(from), end: t0.addingTimeInterval(to), type: 1,
                                           endReason: reason, rate: 1, delivered: delivered, percent: 100))
    }

    private func loopBolus(_ id: String = "b1", at offset: TimeInterval = 0, units: Double, manual: Bool = false,
                           correction: Bool = false, duration: TimeInterval = 60) -> LoopDoseFact {
        LoopDoseFact(id: id, kind: .bolus, start: t0.addingTimeInterval(offset),
                     end: t0.addingTimeInterval(offset + duration), units: units, rate: nil, automatic: false,
                     manual: manual, isPumpCorrection: correction)
    }

    private func loopBasal(_ id: String = "t1", from: TimeInterval, to: TimeInterval, rate: Double) -> LoopDoseFact {
        LoopDoseFact(id: id, kind: .tempBasal, start: t0.addingTimeInterval(from), end: t0.addingTimeInterval(to),
                     units: nil, rate: rate, automatic: true, manual: false, isPumpCorrection: false)
    }

    func testMatchingBolusIsConcordant() {
        let result = PumpCheck.compare(records: [bolusRecord(at: 90, programmed: 4, delivered: 4)],
                                       doses: [loopBolus(units: 4)], coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
        XCTAssertEqual(result.concordant, ["b1"])
        XCTAssertEqual(result.matchedPatches, [12])
        XCTAssertFalse(result.clockSkewed)
    }

    func testPumpDeliveredLessIsLess() throws {
        let result = PumpCheck.compare(records: [bolusRecord(at: 0, programmed: 4, delivered: 2.5)],
                                       doses: [loopBolus(units: 4)], coveredUntil: covered)
        let d = try XCTUnwrap(result.discrepancies.first)
        XCTAssertEqual(result.discrepancies.count, 1)
        XCTAssertEqual(d.kind, .bolus)
        XCTAssertEqual(d.direction, .less)
        XCTAssertEqual(d.delta, -1.5, accuracy: 1e-9)
        XCTAssertEqual(d.loopUnits, 4)
        XCTAssertEqual(d.pumpUnits, 2.5)
        XCTAssertEqual(d.programmedUnits, 4)
        XCTAssertEqual(d.loopDoseID, "b1")
        XCTAssertEqual(d.id, "p12-s5")
        XCTAssertTrue(result.concordant.isEmpty)
        XCTAssertTrue(result.matchedPatches.isEmpty)
    }

    func testPumpBolusWithoutLoopIsMore() throws {
        let result = PumpCheck.compare(records: [bolusRecord(at: 0, programmed: 1, delivered: 1)], doses: [],
                                       coveredUntil: covered)
        let d = try XCTUnwrap(result.discrepancies.first)
        XCTAssertEqual(d.direction, .more)
        XCTAssertEqual(d.loopUnits, 0)
        XCTAssertEqual(d.pumpUnits, 1)
        XCTAssertNil(d.loopDoseID)
        XCTAssertEqual(d.id, "p12-s5")
    }

    func testLoopBolusWithoutPumpIsLess() throws {
        let result = PumpCheck.compare(records: [], doses: [loopBolus(units: 2)], coveredUntil: covered)
        let d = try XCTUnwrap(result.discrepancies.first)
        XCTAssertEqual(result.discrepancies.count, 1)
        XCTAssertEqual(d.direction, .less)
        XCTAssertEqual(d.pumpUnits, 0)
        XCTAssertEqual(d.loopUnits, 2)
        XCTAssertEqual(d.loopDoseID, "b1")
        XCTAssertEqual(d.id, "loop-b1")
        XCTAssertNil(d.sequence)
    }

    func testBelowThresholdIgnored() {
        let small = PumpCheck.compare(records: [bolusRecord(at: 0, programmed: 4.05, delivered: 4.05)],
                                      doses: [loopBolus(units: 4)], coveredUntil: covered)
        XCTAssertTrue(small.discrepancies.isEmpty)
        XCTAssertEqual(small.concordant, ["b1"])
        let exact = PumpCheck.compare(records: [bolusRecord(at: 0, programmed: 4.1, delivered: 4.1)],
                                      doses: [loopBolus(units: 4)], coveredUntil: covered)
        XCTAssertEqual(exact.discrepancies.count, 1)
        XCTAssertEqual(exact.discrepancies.first?.direction, .more)
    }

    func testThreeMinutesApartDoNotMatch() {
        let result = PumpCheck.compare(records: [bolusRecord(at: 180, programmed: 4, delivered: 4)],
                                       doses: [loopBolus(units: 4)], coveredUntil: covered)
        XCTAssertEqual(Set(result.discrepancies.map(\.direction)), [.more, .less])
        XCTAssertEqual(result.discrepancies.count, 2)
    }

    func testClockOffsetApplied() {
        let result = PumpCheck.compare(records: [bolusRecord(at: 150, programmed: 4, delivered: 4, clockOffset: 150)],
                                       doses: [loopBolus(units: 4)], coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
        XCTAssertEqual(result.concordant, ["b1"])
        XCTAssertEqual(result.clockOffset, 150)
        XCTAssertTrue(result.clockSkewed)
    }

    func testRunningBolusAndCurrentBasalIgnored() {
        let running = loopBolus(at: 86_400 - 30, units: 3, duration: 120)
        let current = loopBasal("t9", from: 86_000, to: 90_000, rate: 2)
        let result = PumpCheck.compare(records: [], doses: [running, current], coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
    }

    func testBasalSegmentComparedWhenCovered() throws {
        let result = PumpCheck.compare(records: [basalRecord(seq: 7, from: 0, to: 3_600, delivered: 0.3)],
                                       doses: [loopBasal(from: 0, to: 3_600, rate: 0.9)], coveredUntil: covered)
        let d = try XCTUnwrap(result.discrepancies.first)
        XCTAssertEqual(result.discrepancies.count, 1)
        XCTAssertEqual(d.kind, .basal)
        XCTAssertEqual(d.direction, .less)
        XCTAssertEqual(d.loopUnits, 0.9, accuracy: 1e-9)
        XCTAssertEqual(d.pumpUnits, 0.3, accuracy: 1e-9)
        XCTAssertEqual(d.id, "p12-s7")
        XCTAssertEqual(d.end, t0.addingTimeInterval(3_600))
    }

    func testBasalPoorlyCoveredSkipped() {
        let result = PumpCheck.compare(records: [basalRecord(seq: 7, from: 0, to: 3_600, delivered: 0.3)],
                                       doses: [loopBasal(from: 0, to: 2_880, rate: 0.9)], coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
        XCTAssertTrue(result.concordant.isEmpty)
    }

    func testUnknownPumpStopDetected() throws {
        let records = [basalRecord(seq: 10, from: 0, to: 3_600, reason: 7, delivered: 1),
                       basalRecord(seq: 11, from: 3_600 + 2_700, to: 3_600 + 2_700 + 3_600, delivered: 1)]
        let loop = [loopBasal(from: 0, to: 3_600 + 2_700 + 3_600, rate: 1)]
        let result = PumpCheck.compare(records: records, doses: loop, coveredUntil: covered)
        let d = try XCTUnwrap(result.discrepancies.first)
        XCTAssertEqual(result.discrepancies.count, 1)
        XCTAssertEqual(d.kind, .basalStopped)
        XCTAssertEqual(d.direction, .less)
        XCTAssertEqual(d.pumpUnits, 0)
        XCTAssertEqual(d.loopUnits, 0.75, accuracy: 1e-9)
        XCTAssertEqual(d.start, t0.addingTimeInterval(3_600))
        XCTAssertEqual(d.end, t0.addingTimeInterval(3_600 + 2_700))
    }

    func testGapWithMissingSequenceNotJudged() {
        let records = [basalRecord(seq: 10, from: 0, to: 3_600, reason: 7, delivered: 1),
                       basalRecord(seq: 12, from: 3_600 + 2_700, to: 3_600 + 2_700 + 3_600, delivered: 1)]
        let loop = [loopBasal(from: 0, to: 3_600 + 2_700 + 3_600, rate: 1)]
        let result = PumpCheck.compare(records: records, doses: loop, coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
    }

    func testStopKnownToLoopIsNotReported() {
        let records = [basalRecord(seq: 10, from: 0, to: 3_600, reason: 7, delivered: 1),
                       basalRecord(seq: 11, from: 3_600 + 2_700, to: 3_600 + 2_700 + 3_600, delivered: 1)]
        let suspend = LoopDoseFact(id: "s1", kind: .suspend, start: t0.addingTimeInterval(3_600),
                                   end: t0.addingTimeInterval(3_600 + 2_700), units: nil, rate: nil, automatic: false,
                                   manual: false, isPumpCorrection: false)
        let loop = [loopBasal(from: 0, to: 3_600, rate: 1), suspend, loopBasal("t2", from: 3_600 + 2_700, to: 10_800, rate: 1)]
        let result = PumpCheck.compare(records: records, doses: loop, coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
    }

    func testManualAndCorrectionDosesIgnored() {
        let doses = [loopBolus("m", units: 3, manual: true), loopBolus("c", at: 600, units: 1, correction: true)]
        let result = PumpCheck.compare(records: [], doses: doses, coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.isEmpty)
        XCTAssertTrue(result.concordant.isEmpty)
    }

    func testIdsStableAcrossRuns() {
        let records = [bolusRecord(at: 0, programmed: 4, delivered: 2.5),
                       bolusRecord(seq: 6, at: 900, programmed: 1, delivered: 1)]
        let doses = [loopBolus(units: 4), loopBolus("b9", at: 7_200, units: 2)]
        let first = PumpCheck.compare(records: records, doses: doses, coveredUntil: covered)
        let second = PumpCheck.compare(records: records.reversed(), doses: doses.reversed(), coveredUntil: covered)
        XCTAssertEqual(first.discrepancies.map(\.id), second.discrepancies.map(\.id))
        XCTAssertEqual(Set(first.discrepancies.map(\.id)), ["p12-s5", "p12-s6", "loop-b9"])
    }

    // MARK: - Vie du patch (points 24 et 25), rejeux de cas réels

    func testBolusesOfPreviousPatchNotJudgedAgainstNewPatch() {
        // Patch A lu en partie (jusqu'à t0 + 6 h), patch B activé à t0 + 30 h, tout lu.
        let old = [basalRecord(patch: 101, seq: 1, from: 0, to: 3_600, delivered: 0.75),
                   bolusRecord(patch: 101, seq: 3, at: 600, programmed: 2, delivered: 2)]
        let new = [basalRecord(patch: 102, seq: 1, from: 108_000, to: 111_600, delivered: 0.75)]
        // Bolus du patch A absents de l'historique lu : avant le début du B (à 20 h) et après la fin lue du A.
        let doses = [loopBolus("b101-ok", at: 600, units: 2), loopBolus("b101-tard", at: 72_000, units: 6.9),
                     loopBolus("b102", at: 109_000, units: 3)]
        let result = PumpCheck.compare(records: old + new, doses: doses, coveredUntil: t0.addingTimeInterval(200_000))
        let loopSide = result.discrepancies.filter { $0.direction == .less && $0.kind == .bolus }
        XCTAssertEqual(loopSide.map(\.loopDoseID), ["b102"])
        XCTAssertTrue(result.concordant.contains("b101-ok"))
    }

    func testBolusBeforeFirstRecordOfPatchNotJudged() {
        let result = PumpCheck.compare(records: [basalRecord(patch: 102, seq: 1, from: 10_000, to: 13_600, delivered: 0.75)],
                                       doses: [loopBolus("avant", at: 1_000, units: 5)], coveredUntil: covered)
        XCTAssertTrue(result.discrepancies.filter { $0.kind == .bolus }.isEmpty)
    }

    func testPatchLivesIgnoreRecordsWithoutEvent() {
        let activation = PumpRecord(patchId: 5, sequence: 1, type: 5, readAt: t0)
        XCTAssertTrue(PumpPatchLives.lives(of: [activation], shift: 0).isEmpty)
        XCTAssertTrue(PumpPatchLives.isJudgeable(start: t0, end: t0, lives: []))
    }
}
