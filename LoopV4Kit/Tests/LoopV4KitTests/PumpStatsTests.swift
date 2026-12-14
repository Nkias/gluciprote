import XCTest
@testable import LoopV4Kit

final class PumpStatsTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Paris")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func bolus(patch: Int = 1, seq: Int, at start: Date, programmed: Double, delivered: Double,
                       type: Int = 1) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 1, readAt: date(10, 12),
                   bolus: PumpBolus(start: start, bolusType: type, wizard: false, cause: 0, programmed: programmed,
                                    delivered: delivered, extendedProgrammed: 0, extendedMinutes: 0, extendedDelivered: 0))
    }

    private func basal(patch: Int = 1, seq: Int, from: Date, to: Date, delivered: Double, reason: Int = 0, type: Int = 1,
                       rate: Double = 1) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 2, readAt: date(10, 12),
                   basal: PumpBasalSegment(start: from, end: to, type: type, endReason: reason, rate: rate,
                                           delivered: delivered, percent: 100))
    }

    private func total(patch: Int = 1, seq: Int, day: Date, total: Double, basal: Double, minutes: Int = 1_440) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 9, readAt: date(10, 12),
                   dailyTotal: PumpDailyTotal(date: day, timeZoneOffset: 3_600, minutes: minutes, total: total, basal: basal))
    }

    func testInterruptedBolusFlagged() {
        let records = [bolus(seq: 1, at: date(8, 12), programmed: 4, delivered: 2.5),
                       bolus(seq: 2, at: date(8, 13), programmed: 4, delivered: 4),
                       bolus(seq: 3, at: date(8, 14), programmed: 4, delivered: 3.98),
                       bolus(seq: 4, at: date(8, 15), programmed: 4, delivered: 3.97)]
        let lines = PumpStats.bolusLines(records, from: date(8, 0), to: date(9, 0))
        XCTAssertEqual(lines.map(\.interrupted), [true, false, false, true])
        XCTAssertEqual(lines[0].programmed, 4)
        XCTAssertEqual(lines[0].delivered, 2.5)
        XCTAssertEqual(lines[0].typeLabel, "Normal")
        XCTAssertFalse(lines[0].wizard)
    }

    func testBolusLinesFilteredByPeriod() {
        let records = [bolus(seq: 1, at: date(7, 23, 59), programmed: 1, delivered: 1),
                       bolus(seq: 2, at: date(8, 0), programmed: 1, delivered: 1),
                       bolus(seq: 3, at: date(9, 0), programmed: 1, delivered: 1)]
        XCTAssertEqual(PumpStats.bolusLines(records, from: date(8, 0), to: date(9, 0)).count, 1)
    }

    func testEstimatedEnd() throws {
        let line = try XCTUnwrap(PumpStats.bolusLines([bolus(seq: 1, at: date(8, 12), programmed: 3, delivered: 3)],
                                                      from: date(8, 0), to: date(9, 0)).first)
        XCTAssertEqual(line.estimatedEnd, date(8, 12, 2))
    }

    func testDayTotalsSplitAcrossMidnightAndPatches() throws {
        let records = [basal(seq: 1, from: date(8, 23), to: date(9, 1), delivered: 1.0),
                       bolus(seq: 2, at: date(8, 23, 50), programmed: 2, delivered: 2),
                       bolus(patch: 2, seq: 1, at: date(9, 0, 10), programmed: 1, delivered: 1)]
        let days = [date(8, 0), date(9, 0)]
        let totals = PumpStats.dayTotals(records, days: days, timeZone: tz)
        XCTAssertEqual(totals.count, 2)
        XCTAssertEqual(totals[0].day, date(8, 0))
        XCTAssertEqual(totals[0].bolus, 2, accuracy: 1e-9)
        XCTAssertEqual(totals[0].basal, 0.5, accuracy: 1e-9)
        XCTAssertEqual(totals[0].total, 2.5, accuracy: 1e-9)
        XCTAssertEqual(totals[1].bolus, 1, accuracy: 1e-9)
        XCTAssertEqual(totals[1].basal, 0.5, accuracy: 1e-9)
        XCTAssertNil(totals[0].pumpTotal)
    }

    func testIncompleteDayWhenSequenceMissing() {
        let whole = [basal(seq: 1, from: date(8, 0), to: date(8, 12), delivered: 12),
                     basal(seq: 2, from: date(8, 12), to: date(9, 0), delivered: 12)]
        XCTAssertEqual(PumpStats.dayTotals(whole, days: [date(8, 0)], timeZone: tz).first?.complete, true)
        XCTAssertTrue(PumpStats.gaps(whole).isEmpty)
        let holed = [basal(seq: 1, from: date(8, 0), to: date(8, 12), delivered: 12),
                     basal(seq: 3, from: date(8, 14), to: date(9, 0), delivered: 10)]
        XCTAssertEqual(PumpStats.dayTotals(holed, days: [date(8, 0)], timeZone: tz).first?.complete, false)
        let gaps = PumpStats.gaps(holed)
        XCTAssertEqual(gaps, [DateInterval(start: date(8, 12), end: date(8, 14))])
    }

    func testDayWithoutRecordsOrNotYetReadIsIncomplete() {
        let records = [basal(seq: 1, from: date(8, 0), to: date(9, 0), delivered: 24)]
        let totals = PumpStats.dayTotals(records, days: [date(7, 0), date(8, 0), date(11, 0)], timeZone: tz)
        XCTAssertEqual(totals.map(\.complete), [false, true, false])
    }

    func testPumpTotalShownWhenPresent() {
        let records = [basal(seq: 1, from: date(8, 0), to: date(9, 0), delivered: 20),
                       bolus(seq: 2, at: date(8, 12), programmed: 5, delivered: 5),
                       total(seq: 3, day: date(8, 0), total: 25.5, basal: 20.25)]
        let totals = PumpStats.dayTotals(records, days: [date(8, 0)], timeZone: tz)
        XCTAssertEqual(totals[0].pumpTotal, 25.5)
        XCTAssertEqual(totals[0].total, 25, accuracy: 1e-9)
    }

    func testDaySummaries() throws {
        let records = [basal(seq: 1, from: date(8, 0), to: date(8, 6), delivered: 6),
                       basal(seq: 2, from: date(8, 6), to: date(8, 7), delivered: 0, reason: 7),
                       bolus(seq: 3, at: date(8, 12), programmed: 4, delivered: 4),
                       bolus(seq: 4, at: date(8, 19), programmed: 3, delivered: 3)]
        let summary = try XCTUnwrap(PumpStats.daySummaries(records, days: [date(8, 0)], timeZone: tz).first)
        XCTAssertEqual(summary.bolusCount, 2)
        XCTAssertEqual(summary.stops.count, 1)
        XCTAssertEqual(summary.stops.first?.reasonLabel, "Occlusion")
        XCTAssertEqual(summary.totals.bolus, 7, accuracy: 1e-9)
    }

    func testBasalLines() throws {
        let records = [basal(seq: 1, from: date(8, 6), to: date(8, 7), delivered: 0.3, reason: 6, type: 6, rate: 0.3)]
        let line = try XCTUnwrap(PumpStats.basalLines(records, from: date(8, 0), to: date(9, 0)).first)
        XCTAssertTrue(line.isTemp)
        XCTAssertEqual(line.reasonLabel, "Suspension manuelle")
        XCTAssertEqual(line.rate, 0.3)
    }

    func testReasonLabels() {
        XCTAssertEqual(PumpStats.reasonLabel(0), "Fin normale")
        XCTAssertEqual(PumpStats.reasonLabel(6), "Suspension manuelle")
        XCTAssertEqual(PumpStats.reasonLabel(7), "Occlusion")
        XCTAssertEqual(PumpStats.reasonLabel(4), "Maximum horaire atteint")
        XCTAssertEqual(PumpStats.reasonLabel(5), "Maximum journalier atteint")
        XCTAssertEqual(PumpStats.reasonLabel(99), "Autre fin (code 99)")
        XCTAssertEqual(PumpStats.missingLines, ["Alarmes : non décodées",
                                                "Heure de fin des bolus : estimée (1,5 U/min)",
                                                "Changements de profil : non décodés"])
    }
}
