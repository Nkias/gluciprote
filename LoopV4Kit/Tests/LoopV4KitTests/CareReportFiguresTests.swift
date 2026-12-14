import XCTest
@testable import LoopV4Kit

final class CareReportFiguresTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Paris")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    /// Heure du 8 décembre.
    private func h(_ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date { date(8, hour, minute, second) }

    private let scheduled: (Date, Date) -> Double = { start, end in end.timeIntervalSince(start) / 3600 }

    private func bolus(_ id: String, _ at: Date, _ units: Double, automatic: Bool = false, declared: Bool = false) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: at, kind: .bolus, units: units, declared: declared, automatic: automatic)
    }

    private func build(day: Int = 8, days: Int = 1, insulin: [InsulinLogEntry] = [], actions: [LoopAction] = [],
                       announced: [AnnouncedMealEntry] = [], cuts: [BasalCut] = [], pilot: [PilotLog.Period] = [],
                       pumpRecords: [PumpRecord] = [], checks: [PumpCheckEntry] = [],
                       loopRuns: [Date] = []) -> CareReportFigures {
        CareReportFiguresBuilder.build(from: date(day, 0), to: date(day + days, 0), timeZone: tz, insulin: insulin,
                                       actions: actions, announced: announced, cuts: cuts, pilot: pilot,
                                       pumpRecords: pumpRecords, checks: checks, loopRuns: loopRuns, scheduledBasal: scheduled)
    }

    private func mealDose(_ at: Date) -> LoopAction {
        LoopAction(date: at, kind: .mealDose, mode: .closed, simulated: false, units: 1.5, reason: "repas")
    }

    private func announcedEntry(_ at: Date, sentFirst: Double?, parts: [AnnouncedMealPart]? = nil,
                                type: AnnouncedMealType = .usual) -> AnnouncedMealEntry {
        var entry = AnnouncedMealEntry(date: at, type: type, carbs: 60, totalUnits: 6, proposedFirst: 3, sentFirst: sentFirst)
        entry.parts = parts
        return entry
    }

    func testOriginsSumToDayReport() throws {
        let insulin = [bolus("u1", h(8, 0), 2), bolus("c1", h(10, 0), 0.5, automatic: true),
                       bolus("m1", h(12, 0), 1.5, automatic: true), bolus("j1", h(19, 0, 40), 3),
                       bolus("d1", h(21, 0), 4, declared: true)]
        let figures = build(insulin: insulin, actions: [mealDose(h(12, 0, 30))],
                            announced: [announcedEntry(h(19, 0, 10), sentFirst: 3)])
        let day = try XCTUnwrap(figures.days.first)
        let report = DayReportBuilder.build(dayStart: date(8, 0), now: date(9, 0), timeZone: tz, entries: insulin,
                                            scheduledRate: { _ in 1 }, glucose: [])
        XCTAssertEqual(day.bolusByOrigin.values.reduce(0, +), report.userBolusUnits + report.appBolusUnits, accuracy: 1e-9)
        XCTAssertEqual(day.bolusByOrigin[.user], 2)
        XCTAssertEqual(day.bolusByOrigin[.loopCorrection], 0.5)
        XCTAssertEqual(day.bolusByOrigin[.autoMeal], 1.5)
        XCTAssertEqual(day.bolusByOrigin[.announcedMeal], 3)
        XCTAssertEqual(day.bolusByOrigin[.declared], 4)
        XCTAssertEqual(day.basalDelivered, report.basalDelivered, accuracy: 1e-9)
        XCTAssertEqual(day.basalScheduled, report.basalScheduled, accuracy: 1e-9)
        XCTAssertEqual(day.day, date(8, 0))
    }

    func testDeclaredTwinCountedOnceLikeDayReport() throws {
        let insulin = [bolus("a", h(8, 0), 2), bolus("b", h(8, 1), 2, declared: true)]
        let day = try XCTUnwrap(build(insulin: insulin).days.first)
        XCTAssertEqual(day.bolusByOrigin.values.reduce(0, +), 2, accuracy: 1e-9)
    }

    func testOriginLabels() {
        XCTAssertEqual(BolusOrigin.user.label, "Utilisateur")
        XCTAssertEqual(BolusOrigin.user.label(firstName: "Marc"), "Marc")
        XCTAssertEqual(BolusOrigin.loopCorrection.label, "Correction de Loop")
        XCTAssertEqual(BolusOrigin.autoMeal.label, "Repas automatique")
        XCTAssertEqual(BolusOrigin.announcedMeal.label, "Je mange")
        XCTAssertEqual(BolusOrigin.declared.label, "PDM ou stylo")
    }

    func testAnnouncedFirstGestureCountsAsJeMange() throws {
        let insulin = [bolus("j1", h(19, 0, 40), 3)]
        let day = try XCTUnwrap(build(insulin: insulin, announced: [announcedEntry(h(19, 0, 10), sentFirst: 3)]).days.first)
        XCTAssertEqual(day.bolusByOrigin[.announcedMeal], 3)
        XCTAssertEqual(day.bolusByOrigin[.user], 0)
        XCTAssertEqual(day.announcedByType[.usual], 1)
        // Même heure, autre dose : pas le premier geste.
        let other = try XCTUnwrap(build(insulin: [bolus("x", h(19, 0, 40), 1)],
                                        announced: [announcedEntry(h(19, 0, 10), sentFirst: 3)]).days.first)
        XCTAssertEqual(other.bolusByOrigin[.user], 1)
    }

    func testAnnouncedPartFromBolusScreenCountsAsJeMange() throws {
        let part = AnnouncedMealPart(date: h(13, 0, 20), units: 2, automatic: false)
        let day = try XCTUnwrap(build(insulin: [bolus("p", h(13, 0), 2)],
                                      announced: [announcedEntry(h(12, 0), sentFirst: 1, parts: [part])]).days.first)
        XCTAssertEqual(day.bolusByOrigin[.announcedMeal], 2)
    }

    func testAutoMealPartsCounted() throws {
        let part = AnnouncedMealPart(date: h(15, 0, 30), units: 1, automatic: true)
        let day = try XCTUnwrap(build(insulin: [bolus("a", h(15, 0), 1, automatic: true)],
                                      announced: [announcedEntry(h(14, 0), sentFirst: 2, parts: [part])]).days.first)
        XCTAssertEqual(day.bolusByOrigin[.autoMeal], 1)
        XCTAssertEqual(day.bolusByOrigin[.loopCorrection], 0)
    }

    func testCutsAndMinutes() throws {
        var cut = BasalCut(start: h(14, 0), duration: .minutes(30), mode: .closed, kind: .declaration, pumpSimulated: true)
        cut.end = h(14, 30)
        cut.endReason = .resumed
        var cancelled = BasalCut(start: h(16, 0), duration: .minutes(30), mode: .closed, kind: .declaration, pumpSimulated: true)
        cancelled.end = h(16, 5)
        cancelled.endReason = .cancelled
        let figures = build(cuts: [cut, cancelled])
        let day = try XCTUnwrap(figures.days.first)
        XCTAssertEqual(day.cuts, 1)
        XCTAssertEqual(day.cutMinutes, 30, accuracy: 1e-9)
        XCTAssertEqual(figures.cutsList.count, 1)
        XCTAssertEqual(figures.cutsList.first?.start, h(14, 0))
        XCTAssertEqual(figures.cutsList.first?.end, h(14, 30))
        XCTAssertFalse(figures.cutsList.first?.reason.isEmpty ?? true)
    }

    private func pumpBasal(patch: Int = 1, seq: Int, _ from: Date, _ to: Date, delivered: Double, reason: Int = 0) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 2, readAt: date(10, 12),
                   basal: PumpBasalSegment(start: from, end: to, type: 1, endReason: reason, rate: 1, delivered: delivered,
                                           percent: 100))
    }

    private func pumpBolus(patch: Int = 1, seq: Int, _ at: Date, units: Double) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: seq, type: 1, readAt: date(10, 12),
                   bolus: PumpBolus(start: at, bolusType: 1, wizard: false, cause: 0, programmed: units, delivered: units,
                                    extendedProgrammed: 0, extendedMinutes: 0, extendedDelivered: 0))
    }

    private func check(_ id: String, status: PumpCheckEntry.Status, at: Date) -> PumpCheckEntry {
        let d = PumpCheckDiscrepancy(id: id, kind: .bolus, direction: .more, start: at, loopUnits: 2.5, pumpUnits: 4,
                                     patchId: 1, sequence: 2)
        return PumpCheckEntry(discrepancy: d, detectedAt: at, action: .correctNow, status: status, noticeText: "La pompe a délivré 4 U à 12 h 30, Loop comptait 2,5 U. Insuline active corrigée.",
                              deliverAt: at)
    }

    func testPumpSectionPerDay() throws {
        let records = [pumpBasal(seq: 1, date(8, 0), date(9, 0), delivered: 20), pumpBolus(seq: 2, date(8, 12, 30), units: 4)]
        let figures = build(pumpRecords: records, checks: [check("p1-s2", status: .corrected, at: date(8, 12, 35))])
        let day = try XCTUnwrap(figures.days.first)
        let pump = try XCTUnwrap(day.pump)
        XCTAssertEqual(pump.basal, 20, accuracy: 1e-9)
        XCTAssertEqual(pump.bolus, 4, accuracy: 1e-9)
        XCTAssertEqual(day.discrepancies, 1)
        XCTAssertEqual(day.corrections, 1)
        XCTAssertEqual(figures.discrepancyLines.count, 1)
        XCTAssertNil(build().days.first?.pump)
    }

    func testPatchChangesFromRecords() {
        let records = [pumpBolus(patch: 1, seq: 5, date(8, 8), units: 1), pumpBasal(patch: 2, seq: 1, date(8, 18), date(8, 19), delivered: 1),
                       pumpBolus(patch: 2, seq: 2, date(8, 19, 30), units: 1)]
        XCTAssertEqual(build(pumpRecords: records).patchChanges, [date(8, 18)])
        XCTAssertTrue(build(pumpRecords: [records[0]]).patchChanges.isEmpty)
    }

    func testPumpAlarmLinesReadable() {
        let records = [pumpBasal(seq: 1, date(8, 2), date(8, 3), delivered: 1, reason: 7), pumpBasal(seq: 2, date(8, 3), date(8, 4), delivered: 1)]
        let lines = build(pumpRecords: records).pumpAlarmLines
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("Occlusion"))
        XCTAssertTrue(lines[0].contains("3 h"))
    }

    func testGapsListed() {
        let records = [pumpBasal(seq: 1, date(8, 6), date(8, 7), delivered: 1), pumpBasal(seq: 3, date(8, 9), date(8, 10), delivered: 1)]
        let figures = build(pumpRecords: records, loopRuns: [date(8, 8), date(8, 8, 10), date(8, 8, 20), date(8, 9)])
        XCTAssertEqual(figures.readGaps, [DateInterval(start: date(8, 7), end: date(8, 9))])
        XCTAssertEqual(figures.loopGaps, [DateInterval(start: date(8, 8, 20), end: date(8, 9))])
    }

    func testPilotPeriodsClippedToRange() {
        let periods = [PilotLog.Period(start: date(7, 22), end: date(8, 6), label: "PDM"),
                       PilotLog.Period(start: date(8, 6), end: date(9, 6), label: "Fermée · Gluciprote")]
        let kept = build(pilot: periods).pilotPeriods
        XCTAssertEqual(kept.map(\.label), ["PDM", "Fermée · Gluciprote"])
        XCTAssertEqual(kept[0].start, date(8, 0))
        XCTAssertEqual(kept[1].end, date(9, 0))
    }

    func testAperosAndDaysCount() throws {
        let entries = [announcedEntry(h(18), sentFirst: 1, type: .apero), announcedEntry(h(19), sentFirst: 2),
                       announcedEntry(date(9, 19, 0), sentFirst: 2)]
        let figures = build(days: 2, announced: entries)
        XCTAssertEqual(figures.days.count, 2)
        XCTAssertEqual(figures.days[0].aperos, 1)
        XCTAssertEqual(figures.days[0].announcedByType[.usual], 1)
        XCTAssertEqual(figures.days[1].aperos, 0)
        XCTAssertEqual(figures.days[1].announcedByType[.usual], 1)
    }

    func testLimitsAlwaysListPumpLimits() {
        let limits = build().limits
        for line in PumpStats.missingLines { XCTAssertTrue(limits.contains(line), line) }
    }
}
