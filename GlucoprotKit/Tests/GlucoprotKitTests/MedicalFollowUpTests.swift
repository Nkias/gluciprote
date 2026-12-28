import XCTest
@testable import GlucoprotKit

/// Données fictives seulement.
final class MedicalFollowUpTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        return calendar
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2030, month: 6, day: 20, hour: 12)) ?? .distantPast }

    private func entry(_ kind: MedicalKind, _ value: String, unit: String, second: String = "", bound: String? = nil,
                       date: Date? = nil) -> MedicalEntry? {
        MedicalEntry.make(kind: kind, date: date ?? now, now: now, bound: bound, value: value, secondValue: second, unit: unit,
                          text: value, source: "Laboratoire fictif")
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bilans-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testEntryKeepsTheLaboratoryValueAndUnit() {
        XCTAssertEqual(entry(.hba1c, "6,8", unit: "%")?.display, "6,8 %")
        XCTAssertEqual(entry(.bloodPressure, "120", unit: "mmHg", second: "80")?.display, "120/80 mmHg")
        XCTAssertNil(entry(.bloodPressure, "120", unit: "mmHg"))
        XCTAssertNil(entry(.hba1c, "", unit: "%"))
        XCTAssertNil(entry(.hba1c, "-1", unit: "%"))
        XCTAssertNil(entry(.urea, "5", unit: "%"))
        XCTAssertNil(entry(.mriReport, "  ", unit: ""))
        XCTAssertEqual(entry(.hba1c, "6,8", unit: "%")?.recordedAt, now)
    }

    /// Le laboratoire rend parfois une borne (« > 90 ») : elle est gardée telle quelle, jamais changée en valeur.
    func testBoundIsKeptAsRendered() {
        XCTAssertEqual(entry(.egfr, "90", unit: "mL/min/1,73 m²", bound: ">")?.display, "> 90 mL/min/1,73 m²")
        XCTAssertEqual(entry(.albuminCreatinine, "3", unit: "mg/mmol", bound: "<")?.display, "< 3 mg/mmol")
        XCTAssertNil(entry(.egfr, "90", unit: "mL/min/1,73 m²", bound: "≈"))
        XCTAssertNil(entry(.bloodPressure, "120", unit: "mmHg", second: "80", bound: "<"))
    }

    func testFutureDateIsRefused() {
        XCTAssertNil(entry(.hba1c, "6,8", unit: "%", date: now.addingTimeInterval(60)))
        XCTAssertNotNil(entry(.hba1c, "6,8", unit: "%", date: now.addingTimeInterval(-86_400)))
    }

    func testAbsenceIsWrittenAndMRIHiddenWithoutReport() {
        let report = MedicalFollowUp.report(.init(), unit: .mgdl, now: now, calendar: calendar)
        XCTAssertTrue(report.contains("HbA1c\n  Aucune valeur enregistrée."))
        XCTAssertTrue(report.contains("Triglycérides\n  Aucune valeur enregistrée."))
        XCTAssertTrue(report.contains("Poids\n  Aucune valeur enregistrée."))
        XCTAssertTrue(report.contains("Tension\n  Aucune valeur enregistrée."))
        XCTAssertFalse(report.contains("IRM"))
        XCTAssertTrue(report.contains("Aucun lien de cause à effet n’en est déduit."))
        XCTAssertTrue(report.contains("  Aucun bilan enregistré."))
        XCTAssertFalse(MedicalFollowUp.blocks(.init()).contains { $0.title.contains("IRM") })
    }

    func testReportGivesDateUnitSourceAndGlycemicContext() throws {
        var inputs = MedicalFollowUp.Inputs()
        inputs.entries = [try XCTUnwrap(entry(.creatinine, "80", unit: "µmol/L")),
                          try XCTUnwrap(entry(.mriReport, "Compte rendu fictif", unit: ""))]
        inputs.weights = [WeightEntry(date: now, kg: 70)]
        inputs.lipids = [LipidResult(date: now, triglycerides: 1.2)]
        inputs.readings = [GlucoseReading(date: now.addingTimeInterval(-86_400), mgdl: 120, source: .loop)]
        let report = MedicalFollowUp.report(inputs, unit: .mgdl, now: now, calendar: calendar)
        XCTAssertTrue(report.contains("20/06/2030 : 80 µmol/L (Laboratoire fictif)"))
        XCTAssertTrue(report.contains("70 kg (Pesées enregistrées dans Gluciprote)"))
        XCTAssertTrue(report.contains("1,2 g/L (Bilan lipidique saisi dans Gluciprote)"))
        XCTAssertTrue(report.contains("Compte rendu d’IRM BOLD\n  20/06/2030 : Compte rendu fictif (Laboratoire fictif)"))
        XCTAssertTrue(report.contains("  20/06/2030 : Créatinine : 80 µmol/L\n    Capteur, du 22/03/2030 au 19/06/2030 : période partielle,"))
        // Le compte rendu d'IRM est un texte : il n'entre pas dans la chronologie chiffrée.
        XCTAssertFalse(report.contains("  20/06/2030 : Compte rendu d’IRM BOLD :"))
    }

    /// Chaque chiffre du capteur dit sa période, sa couverture et son unité ; sans mesure, il le dit.
    func testGlycemicContextSaysPeriodCoverageAndUnit() {
        let interval = FollowUpStats.interval(days: 90, now: now, calendar: calendar)
        let full = stride(from: 0.0, to: interval.duration, by: 300).map {
            GlucoseReading(date: interval.start.addingTimeInterval($0), mgdl: 150, source: .loop)
        }
        let stats = FollowUpStats.make(days: 90, now: now, calendar: calendar, readings: full)
        XCTAssertEqual(MedicalFollowUp.context(stats, unit: .gl, calendar: calendar),
                       "Capteur, du 22/03/2030 au 19/06/2030 : couverture 100 %, dans la cible de 0,70 à 1,80 g/L : 100 %, moyenne : 1,50 g/L.")
        XCTAssertEqual(MedicalFollowUp.context(stats, unit: .mgdl, calendar: calendar),
                       "Capteur, du 22/03/2030 au 19/06/2030 : couverture 100 %, dans la cible de 70 à 180 mg/dL : 100 %, moyenne : 150 mg/dL.")
        let partial = FollowUpStats.make(days: 90, now: now, calendar: calendar, readings: Array(full.prefix(288 * 9)))
        XCTAssertEqual(MedicalFollowUp.context(partial, unit: .mgdl, calendar: calendar),
                       "Capteur, du 22/03/2030 au 19/06/2030 : période partielle, couverture 10 %, dans la cible de 70 à 180 mg/dL : 100 %, moyenne : 150 mg/dL.")
        let empty = FollowUpStats.make(days: 90, now: now, calendar: calendar, readings: [])
        XCTAssertEqual(MedicalFollowUp.context(empty, unit: .mgdl, calendar: calendar),
                       "Capteur, du 22/03/2030 au 19/06/2030 : aucune mesure enregistrée.")
    }

    /// Deux unités pour un même bilan : chaque ligne garde la sienne et le bloc le signale, sans conversion.
    func testMixedUnitsAreSaidAndNeverConverted() throws {
        var inputs = MedicalFollowUp.Inputs()
        inputs.entries = [try XCTUnwrap(entry(.hba1c, "6,8", unit: "%")),
                          try XCTUnwrap(entry(.hba1c, "51", unit: "mmol/mol", date: now.addingTimeInterval(-86_400)))]
        let block = try XCTUnwrap(MedicalFollowUp.blocks(inputs).first)
        XCTAssertEqual(block.title, "HbA1c")
        XCTAssertEqual(block.rows.map(\.value), ["6,8 %", "51 mmol/mol"])
        XCTAssertTrue(block.mixedUnits)
        let report = MedicalFollowUp.report(inputs, unit: .mgdl, now: now, calendar: calendar)
        XCTAssertTrue(report.contains("HbA1c\n  Unités différentes selon les lignes : aucune conversion n’est faite.\n  20/06/2030 : 6,8 %"))
        inputs.entries.removeLast()
        XCTAssertEqual(MedicalFollowUp.blocks(inputs).first?.mixedUnits, false)
    }

    func testUnreadableFileIsNeverOverwritten() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(MedicalRecords.fileName)
        XCTAssertEqual(try MedicalRecords.load(from: url), [])
        let value = try XCTUnwrap(entry(.urea, "5", unit: "mmol/L"))
        try MedicalRecords.add(value, to: url)
        XCTAssertEqual(try MedicalRecords.load(from: url), [value])
        try Data("illisible".utf8).write(to: url)
        XCTAssertThrowsError(try MedicalRecords.load(from: url))
        XCTAssertThrowsError(try MedicalRecords.add(value, to: url))
        XCTAssertThrowsError(try MedicalRecords.withdraw(value.id, at: now, from: url))
        XCTAssertEqual(try Data(contentsOf: url), Data("illisible".utf8))
    }

    /// Une saisie retirée reste dans le fichier avec la date du retrait, mais sort de l'écran et du rapport.
    func testWithdrawnEntryStaysInTheFileButLeavesTheReport() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(MedicalRecords.fileName)
        let kept = try XCTUnwrap(entry(.urea, "5", unit: "mmol/L"))
        let withdrawn = try XCTUnwrap(entry(.creatinine, "80", unit: "µmol/L"))
        try MedicalRecords.add(kept, to: url)
        try MedicalRecords.add(withdrawn, to: url)
        let later = now.addingTimeInterval(3600)
        try MedicalRecords.withdraw(withdrawn.id, at: later, from: url)
        let stored = try MedicalRecords.load(from: url)
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored.first { $0.id == withdrawn.id }?.withdrawnAt, later)
        XCTAssertEqual(MedicalRecords.active(stored), [kept])
        // Un second retrait ne change pas la date du premier.
        try MedicalRecords.withdraw(withdrawn.id, at: later.addingTimeInterval(60), from: url)
        XCTAssertEqual(try MedicalRecords.load(from: url).first { $0.id == withdrawn.id }?.withdrawnAt, later)
        let report = MedicalFollowUp.report(.init(entries: stored), unit: .mgdl, now: now, calendar: calendar)
        XCTAssertTrue(report.contains("5 mmol/L"))
        XCTAssertFalse(report.contains("80 µmol/L"))
        XCTAssertTrue(report.contains("Créatinine\n  Aucune valeur enregistrée."))
    }
}
