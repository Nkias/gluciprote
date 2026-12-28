import XCTest
@testable import GlucoprotKit

/// Données fictives seulement.
final class TraceabilityTests: XCTestCase {
    private let id = UUID()
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    private func data(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }

    private func meal(_ date: Date, id: UUID = UUID()) -> Meal {
        var meal = Meal(date: date, items: [], glucose: nil, bolus: 0, moment: .lunch)
        meal.id = id
        return meal
    }

    func testEntryTimeComesOnlyFromTheJournal() {
        let entered = Date(timeIntervalSince1970: 1_900_000_000)
        let journal = Traceability.parse(data([
            MealStepJournal.line(step: "save.done", detail: "repas \(id.uuidString), 2 aliments", at: entered),
            MealStepJournal.line(step: "save.done", detail: "repas \(id.uuidString), 2 aliments", at: entered.addingTimeInterval(60)),
        ]))
        let declared = entered.addingTimeInterval(-1800)
        let traces = Traceability.meals([meal(declared, id: id), meal(declared.addingTimeInterval(-60))],
                                        journal: journal, since: .distantPast)
        XCTAssertEqual(traces.map(\.entered), [entered, nil])
        XCTAssertEqual(traces[0].declared, declared)
    }

    func testFailuresAndUnreadableLines() {
        let date = Date(timeIntervalSince1970: 1_900_000_000)
        let journal = Traceability.parse(data([
            MealStepJournal.line(step: "save.exit", detail: "dosePending : Une dose attend.", at: date),
            "{tronqu",
            MealStepJournal.line(step: "save.start", detail: "3 aliments", at: date),
            MealStepJournal.line(step: "save.split.exit", detail: "Le bolus duo n’est pas parti.", at: date.addingTimeInterval(60)),
        ]))
        XCTAssertEqual(journal.failures, [.init(date: date, text: "Une dose attend."),
                                          .init(date: date.addingTimeInterval(60), text: "Le bolus duo n’est pas parti.")])
        XCTAssertEqual(journal.unreadableLines, 1)
        XCTAssertTrue(journal.entries.isEmpty)
    }

    /// Un repas d'avant le début des saisies complètes est dit incomplet, à la seconde près. Sans date réglée, aucun ne l'est.
    func testMealsBeforeTheCompleteDateAreIncomplete() {
        let limit = now
        let meals = [meal(limit), meal(limit.addingTimeInterval(-1))]
        let traces = Traceability.meals(meals, journal: .init(), since: .distantPast, completeSince: limit)
        XCTAssertEqual(traces.map(\.complete), [true, false])
        XCTAssertEqual(Traceability.completeSince, .distantPast)
        XCTAssertEqual(Traceability.meals(meals, journal: .init(), since: .distantPast).map(\.complete), [true, true])
    }

    // MARK: Reprise

    /// L'heure de mesure est enregistrée ; l'heure de réception ou de saisie ne l'est pas et rien ne la remplace.
    func testMeasureTimesAreNeverInferred() {
        let measured = now.addingTimeInterval(-240)
        let declared = now.addingTimeInterval(-3600)
        let families = Traceability.measures([GlucoseReading(date: measured, mgdl: 110, source: .loop),
                                              GlucoseReading(date: declared, mgdl: 95, source: .manual)], now: now)
        XCTAssertEqual(families.map(\.title), ["Mesure du capteur", "Glycémie saisie"])
        XCTAssertEqual(families[0].status, .observed)
        XCTAssertEqual(families[0].stamps, [.init(role: "Heure de mesure", time: .at(measured)),
                                            .init(role: "Heure de réception", time: .notRecorded)])
        XCTAssertEqual(families[1].status, .manual)
        XCTAssertEqual(families[1].stamps, [.init(role: "Heure de mesure déclarée", time: .at(declared)),
                                            .init(role: "Heure de saisie", time: .notRecorded)])
        // Sans donnée : l'heure de mesure est indisponible, rien ne la remplace.
        let empty = Traceability.measures([], now: now)
        XCTAssertEqual(empty.map(\.status), [.unavailable, .unavailable])
        XCTAssertEqual(empty.map { $0.stamps[0].time }, [.unavailable, .unavailable])
        XCTAssertEqual(empty.map { $0.stamps[1].time }, [.notRecorded, .notRecorded])
        XCTAssertEqual(TraceabilityView.text(.notRecorded), "non enregistrée")
        XCTAssertEqual(TraceabilityView.text(.unavailable), "indisponible")
    }

    /// Les repas sans heure de saisie et ceux d'avant cette date sont comptés et dits.
    func testSummaryCountsMissingEntryTimesAndIncompleteMeals() {
        let limit = Traceability.completeSince
        let known = UUID()
        var journal = Traceability.Journal()
        journal.entries[known] = limit.addingTimeInterval(86_400 + 60)
        let traces = Traceability.meals([meal(limit.addingTimeInterval(86_400), id: known), meal(limit.addingTimeInterval(3600)),
                                         meal(limit.addingTimeInterval(-3600)), meal(limit.addingTimeInterval(-90 * 86_400))],
                                        journal: journal, since: limit.addingTimeInterval(-30 * 86_400))
        // Le repas hors de la fenêtre n'est pas compté.
        XCTAssertEqual(traces.count, 3)
        let summary = Traceability.summary(traces)
        XCTAssertEqual(summary, .init(total: 3, withEntryTime: 1, incomplete: 1))
        XCTAssertEqual(summary.withoutEntryTime, 2)
        XCTAssertEqual(Traceability.summary([]), .init(total: 0, withEntryTime: 0, incomplete: 0))
        XCTAssertEqual(Traceability.incompleteText(1),
                       "1 repas est antérieur au début des saisies complètes : ces saisies sont incomplètes.")
        XCTAssertEqual(Traceability.incompleteText(4),
                       "4 repas sont antérieurs au début des saisies complètes : ces saisies sont incomplètes.")
    }

    /// Un journal absent et un journal illisible ne sont pas confondus avec un journal sans échec.
    func testMissingOrUnreadableJournalIsSaid() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tracabilite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("meal-steps.jsonl")
        XCTAssertEqual(Traceability.load(url), .missing)
        // Un dossier à la place du fichier : présent, mais illisible.
        XCTAssertEqual(Traceability.load(folder), .unreadable)
        MealStepJournal.record("save.done", detail: "repas \(id.uuidString), 1 aliments", at: now, to: url)
        MealStepJournal.recordExit(.loopRefusedCarbs, at: now, to: url)
        guard case .read(let journal) = Traceability.load(url) else { return XCTFail("Le journal n’a pas été lu.") }
        XCTAssertEqual(journal.entries, [id: now])
        XCTAssertEqual(journal.failures, [.init(date: now, text: MealSaveExit.loopRefusedCarbs.message)])
        XCTAssertEqual(journal.unreadableLines, 0)
    }

    func testRevisionsAreMostRecentFirstWithoutTheRepeatedDay() {
        let old = now.addingTimeInterval(-86_400)
        let recent = now.addingTimeInterval(-3600)
        let revisions = Traceability.revisions([(date: old, text: "25/12 : Débit de base de 0 h : 0,50 U/h puis 0,60 U/h"),
                                                (date: recent, text: "Cible modifiée")])
        XCTAssertEqual(revisions.map(\.date), [recent, old])
        XCTAssertEqual(revisions.map(\.text), ["Cible modifiée", "Débit de base de 0 h : 0,50 U/h puis 0,60 U/h"])
        XCTAssertTrue(Traceability.revisions([]).isEmpty)
    }

    /// Sauvegarde : seule la date du dernier export réussi existe. Son absence et son ancienneté sont signalées.
    func testExportStateFollowsTheReminderRule() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        XCTAssertEqual(Traceability.export(lastSuccess: nil, now: now, calendar: calendar), .init(lastSuccess: nil, late: false))
        let recent = now.addingTimeInterval(-10 * 86_400)
        XCTAssertEqual(Traceability.export(lastSuccess: recent, now: now, calendar: calendar), .init(lastSuccess: recent, late: false))
        let old = now.addingTimeInterval(-100 * 86_400)
        XCTAssertEqual(Traceability.export(lastSuccess: old, now: now, calendar: calendar), .init(lastSuccess: old, late: true))
    }
}
