import XCTest
@testable import LoopV4Kit

/// La pompe suspend la basale pendant un bolus : l'écart est normal et ne demande rien (données fictives).
final class PumpBasalPauseTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var paris: TimeZone { TimeZone(identifier: "Europe/Paris")! }

    private func basal(_ delivered: Double, minutes: Double = 10, rate: Double = 1.5) -> PumpRecord {
        PumpRecord(patchId: 9, sequence: 2, type: 2, readAt: t0.addingTimeInterval(3600), clockOffset: 0,
                   basal: PumpBasalSegment(start: t0, end: t0.addingTimeInterval(minutes * 60), type: 6, endReason: 0,
                                           rate: rate, delivered: delivered, percent: 100))
    }
    private func bolus(_ units: Double, after: TimeInterval = 60, patch: Int = 9) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: 1, type: 1, readAt: t0.addingTimeInterval(3600), clockOffset: 0,
                   bolus: PumpBolus(start: t0.addingTimeInterval(after), bolusType: 1, wizard: false, cause: 0,
                                    programmed: units, delivered: units, extendedProgrammed: 0, extendedMinutes: 0,
                                    extendedDelivered: 0))
    }
    /// Loop croit 1,5 U/h pendant 10 min : 0,25 U.
    private func check(_ records: [PumpRecord]) -> PumpCheckDiscrepancy? {
        let dose = LoopDoseFact(id: "b", kind: .tempBasal, start: t0, end: t0.addingTimeInterval(600), units: nil,
                                rate: 1.5, automatic: true, manual: false, isPumpCorrection: false)
        return PumpCheck.compare(records: records, doses: [dose], coveredUntil: t0.addingTimeInterval(3600))
            .discrepancies.first { $0.kind == .basal }
    }

    func testPauseDuringBolusAsksNothing() throws {
        // Bolus de 7,5 U : 5 min de pause, soit 0,125 U, plus 0,1 U d'arrondi. Manque observé : 0,2 U.
        let d = try XCTUnwrap(check([bolus(7.5), basal(0.05)]))
        XCTAssertEqual(d.pausedByBolus, true)
        let (action, notice) = PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: t0, timeZone: paris)
        XCTAssertEqual(action, .observeOnly)
        XCTAssertFalse(notice.asksConfirmation)
        XCTAssertFalse(notice.text.contains("Corriger"))
        let journal = PumpCheckJournal(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        journal.add([PumpCheckEntry(discrepancy: d, detectedAt: t0, action: action, status: .observed,
                                    noticeText: notice.text, deliverAt: t0)])
        XCTAssertTrue(journal.dueNotices(now: t0.addingTimeInterval(60)).isEmpty)
    }

    func testRealShortfallStillAsks() throws {
        // Sans bolus, bolus d'un autre patch, bolus hors du segment ou manque trop grand : l'alerte reste.
        for records in [[basal(0.05)], [bolus(7.5, patch: 8), basal(0.05)], [bolus(7.5, after: 900), basal(0.05)],
                        [bolus(1), basal(0)], [bolus(0.1), basal(0.15)]] {
            let d = try XCTUnwrap(check(records))
            XCTAssertNil(d.pausedByBolus)
            XCTAssertEqual(PumpCheckPolicy.decide(d, phase: .active, clockSkewed: false, now: t0, timeZone: paris).0,
                           .askConfirmation)
        }
    }

    func testMoreInsulinThanExpectedIsNeverHidden() throws {
        let d = try XCTUnwrap(check([bolus(7.5), basal(0.5)]))
        XCTAssertEqual(d.direction, .more)
        XCTAssertNil(d.pausedByBolus)
    }

    func testOldRequestsAreClosedButAnswersAreKept() throws {
        var d = try XCTUnwrap(check([bolus(7.5), basal(0.05)]))
        d.pausedByBolus = nil  // demande créée par une version antérieure
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = PumpCheckJournal(fileURL: url)
        let entry = PumpCheckEntry(discrepancy: d, detectedAt: t0, action: .askConfirmation,
                                   status: .awaitingConfirmation, noticeText: "ancien", deliverAt: t0)
        journal.add([entry])
        journal.resolvePausedBasal(records: [basal(0.05)], now: t0)
        XCTAssertEqual(journal.entries, [entry])
        XCTAssertEqual(journal.reviewableIDs, [entry.id])
        journal.update(id: entry.id) { $0.status = .declined }
        journal.resolvePausedBasal(records: [bolus(7.5), basal(0.05)], now: t0)
        XCTAssertEqual(journal.entries.first?.status, .declined)
        journal.update(id: entry.id) { $0.status = .awaitingConfirmation }
        journal.resolvePausedBasal(records: [bolus(7.5), basal(0.05)], now: t0)
        let closed = try XCTUnwrap(PumpCheckJournal(fileURL: url).entries.first)
        XCTAssertEqual(closed.status, .observed)
        XCTAssertNotNil(closed.notifiedAt)
        XCTAssertTrue(PumpReviewList([closed], focus: nil).pending.isEmpty)
        XCTAssertTrue(journal.reviewableIDs.isEmpty)
    }

    /// Basale lue avant le bolus pendant une synchronisation : la demande créée se clôt à la lecture suivante.
    func testBolusReadLaterClosesTheRequest() throws {
        let d = try XCTUnwrap(check([basal(0.05)]))
        XCTAssertNil(d.pausedByBolus)
        let journal = PumpCheckJournal(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        journal.add([PumpCheckEntry(discrepancy: d, detectedAt: t0, action: .askConfirmation, status: .awaitingConfirmation,
                                    noticeText: "ancien", deliverAt: t0)])
        let dose = LoopDoseFact(id: "b", kind: .tempBasal, start: t0, end: t0.addingTimeInterval(600), units: nil,
                                rate: 1.5, automatic: true, manual: false, isPumpCorrection: false)
        let next = PumpCheck.compare(records: [bolus(7.5), basal(0.05)], doses: [dose],
                                     coveredUntil: t0.addingTimeInterval(3600))
        journal.noteRead(next, now: t0.addingTimeInterval(60))
        XCTAssertEqual(journal.entries.first?.status, .observed)
    }

    /// Bolus réellement livré, signalé « 0 U » 48 h plus tard, dont la mention « confirmé » a été effacée par l'alerte.
    func testFalseZeroIsClosedByThePumpRecordAlone() throws {
        let start = t0.addingTimeInterval(-48 * 3600 - 10)
        let d = PumpCheckDiscrepancy(id: "loop-x", kind: .bolus, direction: .less, start: start, loopUnits: 2,
                                     pumpUnits: 0, loopDoseID: "x", patchId: 9)
        let entry = PumpCheckEntry(discrepancy: d, detectedAt: t0, action: .askConfirmation,
                                   status: .awaitingConfirmation, noticeText: "ancien", deliverAt: t0)
        let line = InsulinLogEntry(id: "x", date: start, kind: .bolus, units: 2, declared: false,
                                   pump: PumpDoseCheck(confirmed: false, delivered: 0, loopUnits: 2, discrepancyID: "loop-x"))
        func record(_ units: Double, readAt: Date) -> PumpRecord {
            PumpRecord(patchId: 9, sequence: 4, type: 1, readAt: readAt, clockOffset: 0,
                       bolus: PumpBolus(start: start, bolusType: 1, wizard: false, cause: 0, programmed: units,
                                        delivered: units, extendedProgrammed: 0, extendedMinutes: 0, extendedDelivered: 0))
        }
        func status(_ records: [PumpRecord]) -> PumpCheckEntry.Status? {
            let journal = PumpCheckJournal(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            journal.add([entry])
            journal.resolveBoundaryEvidence(records: records, lines: [line], now: t0.addingTimeInterval(60))
            return journal.entries.first?.status
        }
        let read = start.addingTimeInterval(300)
        XCTAssertEqual(status([record(2, readAt: read)]), .observed)
        // Rien à la pompe, livraison partielle ou deux lignes possibles : la demande reste.
        XCTAssertEqual(status([]), .awaitingConfirmation)
        XCTAssertEqual(status([record(1.5, readAt: read)]), .awaitingConfirmation)
        XCTAssertEqual(status([record(2, readAt: read), record(2, readAt: read)]), .awaitingConfirmation)
    }
}
