import XCTest
@testable import LoopV4Kit

final class CareDayDataTests: XCTestCase {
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

    private let flat: (Date) -> Double = { _ in 1 }

    private func build(day: Int = 8, insulin: [InsulinLogEntry] = [], actions: [LoopAction] = [],
                       announced: [AnnouncedMealEntry] = [], cuts: [BasalCut] = [], pilot: [PilotLog.Period] = [],
                       pumpRecords: [PumpRecord] = [], checks: [PumpCheckEntry] = [], detections: [MealDetection] = [],
                       schedule: ((Date) -> Double)? = nil) -> CareDayData {
        CareDayDataBuilder.day(date(day, 0), timeZone: tz, insulin: insulin, actions: actions, announced: announced,
                               cuts: cuts, pilot: pilot, pumpRecords: pumpRecords, checks: checks, detections: detections,
                               scheduledBasal: schedule ?? flat)
    }

    private func area(_ steps: [DeliveredBasalStep]) -> Double {
        steps.reduce(0) { $0 + $1.rate * $1.end.timeIntervalSince($1.start) / 3600 }
    }

    private func temp(_ id: String, _ from: Date, _ to: Date, rate: Double) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: from, end: to, kind: .tempBasal, rate: rate, declared: false, automatic: true)
    }

    private func bolus(_ id: String, _ at: Date, _ units: Double, automatic: Bool = false, declared: Bool = false) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: at, kind: .bolus, units: units, declared: declared, automatic: automatic)
    }

    private func pumpBasal(seq: Int, _ from: Date, _ to: Date, delivered: Double) -> PumpRecord {
        PumpRecord(patchId: 1, sequence: seq, type: 2, readAt: date(9, 8),
                   basal: PumpBasalSegment(start: from, end: to, type: 1, endReason: 0, rate: 1, delivered: delivered, percent: 100))
    }

    private func pumpBolus(seq: Int, _ at: Date, units: Double, readAt: Date? = nil) -> PumpRecord {
        PumpRecord(patchId: 1, sequence: seq, type: 1, readAt: readAt ?? date(9, 8),
                   bolus: PumpBolus(start: at, bolusType: 1, wizard: false, cause: 0, programmed: units, delivered: units,
                                    extendedProgrammed: 0, extendedMinutes: 0, extendedDelivered: 0))
    }

    func testDeliveredBasalCoversDayWithCutsAndTemps() throws {
        var cut = BasalCut(start: h(14), duration: .minutes(30), mode: .closed, kind: .zeroTempBasal, pumpSimulated: false)
        cut.end = h(14, 30)
        cut.endReason = .planned
        let insulin = [temp("t1", h(10), h(11), rate: 0.2), temp("z1", h(14), h(14, 30), rate: 0),
                       InsulinLogEntry(id: "s1", date: h(18), end: h(18, 20), kind: .suspend, declared: false)]
        let data = build(insulin: insulin, cuts: [cut])
        let report = DayReportBuilder.build(dayStart: date(8, 0), now: date(9, 0), timeZone: tz, entries: insulin,
                                            scheduledRate: { _ in 1 }, glucose: [])
        XCTAssertEqual(area(data.deliveredBasal), report.basalDelivered, accuracy: 0.01)
        XCTAssertEqual(data.deliveredBasal.first?.start, date(8, 0))
        XCTAssertEqual(data.deliveredBasal.last?.end, date(9, 0))
        for (a, b) in zip(data.deliveredBasal, data.deliveredBasal.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        XCTAssertEqual(data.deliveredBasal.first { $0.start == h(10) }?.kind, .temp)
        XCTAssertEqual(data.deliveredBasal.first { $0.start == h(14) }?.kind, .cut)
        XCTAssertEqual(data.deliveredBasal.first { $0.start == h(18) }?.kind, .suspended)
        XCTAssertEqual(data.deliveredBasal.first?.kind, .scheduled)
        XCTAssertEqual(data.night, DateInterval(start: date(8, 0), end: date(8, 6)))
    }

    func testScheduledStepsFollowSchedule() {
        let schedule: (Date) -> Double = { t in
            if t < self.h(6) { return 0.8 }
            return t < self.h(22) ? 1.0 : 0.9
        }
        let data = build(schedule: schedule)
        XCTAssertEqual(data.scheduledBasal, [BasalStep(start: date(8, 0), end: h(6), rate: 0.8),
                                             BasalStep(start: h(6), end: h(22), rate: 1.0),
                                             BasalStep(start: h(22), end: date(9, 0), rate: 0.9)])
    }

    func testPumpConfirmedSegmentsMarked() {
        let records = [pumpBasal(seq: 1, h(8), h(9), delivered: 1.0), pumpBasal(seq: 2, h(10), h(11), delivered: 0.3)]
        let data = build(pumpRecords: records)
        let confirmed = data.deliveredBasal.filter(\.pumpConfirmed)
        XCTAssertEqual(confirmed.count, 1)
        XCTAssertEqual(confirmed.first?.start, h(8))
        XCTAssertEqual(confirmed.first?.end, h(9))
        XCTAssertEqual(area(data.deliveredBasal), 24, accuracy: 1e-9)
    }

    func testBolusOriginsAndMarks() throws {
        let insulin = [bolus("u1", h(12), 2), bolus("c1", h(15), 1, automatic: true), bolus("d1", h(20), 3, declared: true),
                       bolus("late", h(23), 1)]
        let records = [pumpBolus(seq: 1, h(12, 0, 30), units: 2, readAt: h(21)), pumpBolus(seq: 2, h(15), units: 0.5, readAt: h(21))]
        let data = build(insulin: insulin, pumpRecords: records)
        XCTAssertEqual(data.boluses.map(\.date), [h(12), h(15), h(20), h(23)])
        XCTAssertEqual(data.boluses.map(\.origin), [.user, .loopCorrection, .declared, .user])
        XCTAssertEqual(data.boluses.map(\.mark), [.confirmed, .discrepancy, nil, nil])
        XCTAssertEqual(data.boluses.map(\.units), [2, 1, 3, 1])
    }

    func testNoMarksWithoutPumpData() {
        let data = build(insulin: [bolus("u1", h(12), 2)])
        XCTAssertEqual(data.boluses.map(\.mark), [nil])
    }

    func testCheckEntryMarksDiscrepancy() {
        let d = PumpCheckDiscrepancy(id: "p1-s9", kind: .bolus, direction: .less, start: h(12), loopUnits: 2, pumpUnits: 1,
                                     loopDoseID: "u1", patchId: 1, sequence: 9)
        let entry = PumpCheckEntry(discrepancy: d, detectedAt: h(12, 5), action: .observeOnly, status: .observed,
                                   noticeText: "x", deliverAt: h(12, 5))
        let data = build(insulin: [bolus("u1", h(12), 2)], checks: [entry])
        XCTAssertEqual(data.boluses.map(\.mark), [.discrepancy])
    }

    func testPilotBandsClipped() {
        let periods = [PilotLog.Period(start: date(7, 20), end: h(7), label: "PDM"),
                       PilotLog.Period(start: h(7), end: date(9, 5), label: "Fermée · Gluciprote"),
                       PilotLog.Period(start: date(9, 5), end: date(9, 9), label: "PDM")]
        let bands = build(pilot: periods).pilotBands
        XCTAssertEqual(bands.count, 2)
        XCTAssertEqual(bands[0].start, date(8, 0))
        XCTAssertEqual(bands[0].end, h(7))
        XCTAssertEqual(bands[0].label, "PDM")
        XCTAssertEqual(bands[1].end, date(9, 0))
        XCTAssertEqual(bands[1].label, "Fermée · Gluciprote")
    }

    func testSegmentAcrossMidnightSplit() throws {
        let insulin = [temp("t1", h(23), date(9, 1), rate: 0.5)]
        let first = build(insulin: insulin)
        let second = build(day: 9, insulin: insulin)
        let late = try XCTUnwrap(first.deliveredBasal.last)
        XCTAssertEqual(late.start, h(23))
        XCTAssertEqual(late.end, date(9, 0))
        XCTAssertEqual(late.rate, 0.5)
        XCTAssertEqual(late.kind, .temp)
        let early = try XCTUnwrap(second.deliveredBasal.first)
        XCTAssertEqual(early.start, date(9, 0))
        XCTAssertEqual(early.end, date(9, 1))
        XCTAssertEqual(early.rate, 0.5)
        XCTAssertEqual(second.deliveredBasal.dropFirst().first?.kind, .scheduled)
    }

    func testAnnouncedAndDetectedCarbs() {
        let meal = AnnouncedMealEntry(date: h(12, 5), type: .apero, carbs: 20, totalUnits: 1, proposedFirst: 1)
        let other = AnnouncedMealEntry(date: date(9, 12), type: .usual, carbs: 60, totalUnits: 5, proposedFirst: 3)
        let detected = [MealDetection(detector: "kalman", estimatedStart: h(19), detectedAt: h(19, 20), carbs: 55, revisedCarbs: 62,
                                      confidence: 0.8),
                        MealDetection(detector: "kalman", estimatedStart: date(9, 8), detectedAt: date(9, 8, 20), carbs: 30,
                                      confidence: 0.8)]
        let data = build(announced: [meal, other], detections: detected)
        XCTAssertEqual(data.announcedCarbs.count, 1)
        XCTAssertEqual(data.announcedCarbs.first?.0, h(12, 5))
        XCTAssertEqual(data.announcedCarbs.first?.1, .apero)
        XCTAssertEqual(data.detectedCarbs.count, 1)
        XCTAssertEqual(data.detectedCarbs.first?.0, h(19))
        XCTAssertEqual(data.detectedCarbs.first?.1, 62)
    }

    func testEventfulDaysOnly() {
        let days = [date(8, 0), date(9, 0), date(10, 0)]
        let glucose: [(Date, Double)] = [(h(8), 65), (h(12), 120), (date(9, 9), 120), (date(9, 10), 260), (date(10, 9), 80),
                                         (date(10, 14), 240)]
        // 8 : hypo, 9 : au-dessus de 250, 10 : 80 à 240 seulement.
        XCTAssertEqual(CareDayDataBuilder.selectedDays(days, glucose: glucose, onlyEventful: true, timeZone: tz),
                       [date(8, 0), date(9, 0)])
        XCTAssertEqual(CareDayDataBuilder.selectedDays(days, glucose: glucose, onlyEventful: false, timeZone: tz), days)
    }
}
