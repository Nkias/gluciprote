import XCTest
@testable import LoopV4Kit

final class DayReportTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: hour, minute: minute))!
    }

    private func bolus(_ units: Double, _ at: Date, auto: Bool = false, declared: Bool = false) -> InsulinLogEntry {
        InsulinLogEntry(id: UUID().uuidString, date: at, kind: .bolus, units: units, declared: declared, automatic: auto)
    }

    func testBasalAndBolusSplit() {
        let entries = [
            // Coupure de 0 h à 6 h, hausse à 2 U/h de 12 h à 13 h.
            InsulinLogEntry(id: "a", date: date(0), end: date(6), kind: .tempBasal, rate: 0, declared: false, automatic: true),
            InsulinLogEntry(id: "b", date: date(12), end: date(13), kind: .tempBasal, rate: 2, declared: false, automatic: true),
            bolus(5, date(19, 17), auto: true), bolus(5, date(19, 34), auto: true),
            bolus(7, date(19, 43)),
            // Même dose notée deux fois.
            bolus(6.2, date(6, 40), declared: true), bolus(6.2, date(6, 41)),
        ]
        let report = DayReportBuilder.build(dayStart: date(0), now: date(23, 59), timeZone: paris, entries: entries,
                                            scheduledRate: { _ in 1 }, glucose: [], autoMealSends: [date(19, 17), date(19, 34)])
        // Programmée : 1 U/h sur ~24 h ; délivrée : 6 h à 0, 1 h à 2.
        XCTAssertEqual(report.basalScheduled, 23 + 59.0 / 60, accuracy: 0.01)
        XCTAssertEqual(report.basalDelivered, report.basalScheduled - 6 + 1, accuracy: 0.01)
        XCTAssertEqual(report.appBolusUnits, 10, accuracy: 1e-9)
        XCTAssertEqual(report.userBolusUnits, 13.2, accuracy: 1e-9)
        XCTAssertEqual(report.userBolusCount, 2)
        XCTAssertEqual(report.nightLoweredShare ?? 0, 1, accuracy: 1e-9)
        XCTAssertTrue(report.bad.contains { $0.contains("noté deux fois") })
        XCTAssertTrue(report.bad.contains { $0.contains("double bolus") })
        XCTAssertTrue(report.advice.contains { $0.contains("basale de nuit") })
    }

    func testGlucoseVerdicts() {
        var points: [GlucosePoint] = []
        for minute in stride(from: 0, to: 600, by: 5) {
            let value: Double = minute < 120 ? 120 : (minute < 130 ? 65 : 150)
            points.append(GlucosePoint(date: date(8).addingTimeInterval(Double(minute) * 60), mgdl: value))
        }
        let report = DayReportBuilder.build(dayStart: date(0), now: date(18), timeZone: paris, entries: [],
                                            scheduledRate: { _ in nil }, glucose: points)
        XCTAssertEqual(report.lows.count, 1)
        XCTAssertTrue(report.bad.contains { $0.hasPrefix("Hypo à 10:00") })
        XCTAssertTrue(report.good.contains { $0.contains("dans la cible") })
        XCTAssertEqual(report.basalDelivered, 0)
    }

    // MARK: - Données de la pompe (v98, tâche 26)

    /// Journée à 1 U/h de basale (24 U sur 24 h) et 10 U de bolus, bolus envoyé par Loop.
    private func report(pump: PumpDayTotals?, readings: [ReservoirCheck.Reading] = []) -> DayReport {
        DayReportBuilder.build(dayStart: date(0), now: date(0).addingTimeInterval(24 * 3600), timeZone: paris,
                               entries: [bolus(10, date(12), auto: true)], scheduledRate: { _ in 1 }, glucose: [],
                               pumpTotals: pump, reservoirReadings: readings)
    }

    private func totals(bolus: Double, basal: Double, complete: Bool) -> PumpDayTotals {
        PumpDayTotals(day: date(0), bolus: bolus, basal: basal, total: bolus + basal, pumpTotal: nil, complete: complete)
    }

    func testPumpLineConfirmed() {
        let r = report(pump: totals(bolus: 10.05, basal: 24.0, complete: true))
        XCTAssertEqual(r.pumpLine, "Confirmé par la pompe")
        XCTAssertEqual(r.pumpBolusUnits, 10.05)
    }

    func testPumpLineShowsOnlyDifferingFigure() {
        XCTAssertEqual(report(pump: totals(bolus: 12.4, basal: 24, complete: true)).pumpLine, "Selon la pompe : bolus 12,4 U")
        XCTAssertEqual(report(pump: totals(bolus: 10, basal: 9.8, complete: true)).pumpLine, "Selon la pompe : basale 9,8 U")
        XCTAssertEqual(report(pump: totals(bolus: 12.4, basal: 9.8, complete: true)).pumpLine,
                       "Selon la pompe : bolus 12,4 U, basale 9,8 U")
        // Écart de 0,1 U : c'est un écart (seuil de la vérification).
        XCTAssertEqual(report(pump: totals(bolus: 10.1, basal: 24, complete: true)).pumpLine, "Selon la pompe : bolus 10,1 U")
    }

    func testPumpLineHiddenWhenIncomplete() {
        XCTAssertNil(report(pump: totals(bolus: 12.4, basal: 24, complete: false)).pumpLine)
        XCTAssertNil(report(pump: nil).pumpLine)
    }

    func testOldDayReportDecodes() throws {
        let encoder = JSONEncoder()
        var json = try JSONSerialization.jsonObject(with: encoder.encode(report(pump: nil))) as! [String: Any]
        for key in ["pumpBolusUnits", "pumpBasalUnits", "pumpComplete", "reservoirCounted", "reservoirDelivered"] {
            json.removeValue(forKey: key)
        }
        let old = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(DayReport.self, from: old)
        XCTAssertNil(decoded.pumpLine)
        XCTAssertNil(decoded.reservoirLine)
        XCTAssertEqual(decoded.userBolusUnits, 0)
    }

    func testMarkText() {
        var entry = bolus(2, date(12))
        XCTAssertNil(entry.pumpMark, "rien si la pompe n'a rien dit")
        entry.pump = PumpDoseCheck(confirmed: true, delivered: 2)
        XCTAssertEqual(entry.pumpMark, "confirmé par la pompe")
        entry.pump = PumpDoseCheck(confirmed: false, programmed: 4, delivered: 2.5, loopUnits: 4, discrepancyID: "x")
        XCTAssertEqual(entry.pumpMark, "écart")
        XCTAssertEqual(InsulinLogRow.make(entries: [entry], actions: []).first?.pumpMark, "écart")
    }

    func testPumpDetailLines() {
        var entry = bolus(4, date(12, 30))
        entry.pump = PumpDoseCheck(confirmed: false, programmed: 4, delivered: 2.5, loopUnits: 4, discrepancyID: "x")
        let lines = InsulinLogRow.make(entries: [entry], actions: [], timeZone: paris).first!.pumpDetailLines(timeZone: paris)
        XCTAssertEqual(lines.map(\.label), ["Programmé", "Délivré selon la pompe", "Ce que Loop comptait", "Début", "Fin (estimée)"])
        XCTAssertEqual(lines.map(\.value), ["4 U", "2,5 U", "4 U", "12 h 30", "12 h 31"])
    }

    // MARK: - Réservoir (R5)

    func testReservoirLineOnTheDay() {
        // Le réservoir baisse de 30 U en 24 h, Loop compte 24 + 10 = 34 U... lectures toutes les 6 h.
        let hours = [0, 6, 12, 18, 24]
        let drops: [Double] = [200, 190, 175, 170, 160]
        let readings = zip(hours, drops).map { ReservoirCheck.Reading(date: date(0).addingTimeInterval(Double($0) * 3600), units: $1) }
        let r = report(pump: nil, readings: readings)
        // Délivré 40 U contre 34 U comptés : écart de 6 U, au-dessus du seuil de 2 U.
        XCTAssertEqual(r.reservoirDelivered ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(r.reservoirLine, "Réservoir : Loop compte \(LoopActions.number(r.reservoirCounted ?? 0)) U, la pompe a délivré 40 U.")
        // Sans lectures : rien.
        XCTAssertNil(report(pump: nil).reservoirLine)
    }
}

final class ReservoirDayLogTests: XCTestCase {
    func testRecordsOnlyChangesOrEveryHalfHour() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reservoir-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ReservoirDayLog(directory: dir)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
        log.record(units: 100, at: at(0), now: at(0))
        log.record(units: 100, at: at(5), now: at(5))      // inchangée : rien
        log.record(units: 99, at: at(10), now: at(10))     // changée : écrite
        log.record(units: 99, at: at(45), now: at(45))     // 35 min plus tard : écrite
        log.record(units: .nan, at: at(50), now: at(50))   // invalide : rien
        let readings = log.readings(from: at(-1), to: at(60))
        XCTAssertEqual(readings.map(\.units), [100, 99, 99])
    }
}
