import XCTest
@testable import GlucoprotKit

/// Vue « Recherche » (V106, lot J) : rapports calculés sur le Mac, consultés en lecture seule. Données fictives.
final class ResearchReportsTests: XCTestCase {
    private var folder: URL!
    private var inbox: URL!
    private var store: ResearchReportStore!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("recherche-" + UUID().uuidString)
        folder = base.appendingPathComponent("Recherche")
        inbox = base.appendingPathComponent("arrivee")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        store = ResearchReportStore(directory: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = inbox.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private let complete = """
    ---
    titre: Classement des détecteurs de repas
    genere: 2026-01-10T03:40:00+01:00
    donnees_jusqu_au: 2026-01-09T22:00:00+01:00
    source: Mac, banc de détection des repas
    lacunes: 2 jours sans capteur
    version: 3
    ---
    # Titre du corps

    | Rang | Détecteur |
    """

    // MARK: En-tête

    func testHeaderGivesTitleDatesSourceAndGaps() {
        let header = ResearchReportHeader(text: complete)
        XCTAssertEqual(header.title, "Classement des détecteurs de repas")
        XCTAssertEqual(header.generated, date("2026-01-10T03:40:00+01:00"))
        XCTAssertEqual(header.dataThrough, date("2026-01-09T22:00:00+01:00"))
        XCTAssertEqual(header.source, "Mac, banc de détection des repas")
        XCTAssertEqual(header.gaps, "2 jours sans capteur")
    }

    func testBodyLeavesTheHeaderOut() {
        let header = ResearchReportHeader(text: complete)
        XCTAssertTrue(header.body.hasPrefix("# Titre du corps"))
        XCTAssertFalse(header.body.contains("donnees_jusqu_au"))
    }

    func testReportWithoutHeaderTakesItsFirstHeadingAsTitle() {
        let header = ResearchReportHeader(text: "Quelques mots.\n\n## Mesure des pistes\n\nTexte.")
        XCTAssertEqual(header.title, "Mesure des pistes")
        XCTAssertNil(header.generated)
        XCTAssertNil(header.dataThrough)
        XCTAssertNil(header.source)
        XCTAssertEqual(header.body, "Quelques mots.\n\n## Mesure des pistes\n\nTexte.")
    }

    func testReportWithoutHeaderNorHeadingHasNoTitleOfItsOwn() {
        XCTAssertNil(ResearchReportHeader(text: "Texte seul.").title)
    }

    func testUnclosedHeaderIsPlainBody() {
        let text = "---\ntitre: Sans fin\nTexte."
        let header = ResearchReportHeader(text: text)
        XCTAssertNil(header.title)
        XCTAssertEqual(header.body, text)
    }

    func testDatesAcceptTimestampsAndPlainDays() {
        XCTAssertEqual(ResearchReportHeader.date("2026-01-10T03:40:00+01:00"), date("2026-01-10T03:40:00+01:00"))
        XCTAssertEqual(ResearchReportHeader.date("2026-01-10T02:40:00Z"), date("2026-01-10T02:40:00Z"))
        let day = ResearchReportHeader.date("2026-01-10").map { Calendar.current.dateComponents([.year, .month, .day, .hour], from: $0) }
        XCTAssertEqual([day?.year, day?.month, day?.day, day?.hour], [2026, 1, 10, 0])
        let minute = ResearchReportHeader.date("2026-01-10 21:05").map { Calendar.current.dateComponents([.day, .hour, .minute], from: $0) }
        XCTAssertEqual([minute?.day, minute?.hour, minute?.minute], [10, 21, 5])
        XCTAssertNil(ResearchReportHeader.date("hier soir"))
        XCTAssertNil(ResearchReportHeader.date(""))
    }

    // MARK: Dossier des rapports

    func testNothingIsListedBeforeTheFirstReport() {
        XCTAssertEqual(store.reports(), [])
        XCTAssertEqual(store.count, 0)
    }

    func testImportCopiesTheFileAndLeavesTheOriginal() throws {
        let source = try file("classement.md", complete)
        let report = try store.add(from: source)
        XCTAssertEqual(report.id, "classement.md")
        XCTAssertEqual(report.title, "Classement des détecteurs de repas")
        XCTAssertEqual(report.kind, .text)
        XCTAssertEqual(report.source, "Mac, banc de détection des repas")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(store.reports().map(\.id), ["classement.md"])
        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.text(of: report)?.hasPrefix("# Titre du corps"), true)
    }

    func testImportNeverOverwritesAReportOfTheSameName() throws {
        let first = try store.add(from: file("rapport.md", "# Premier"))
        let second = try store.add(from: file("rapport.md", "# Second"))
        XCTAssertEqual(first.id, "rapport.md")
        XCTAssertEqual(second.id, "rapport (2).md")
        XCTAssertEqual(store.text(of: first), "# Premier")
        XCTAssertEqual(store.text(of: second), "# Second")
    }

    func testReportWithoutTitleShowsItsFileName() throws {
        let report = try store.add(from: file("mesure du dimanche.txt", "Texte seul."))
        XCTAssertEqual(report.title, "mesure du dimanche")
    }

    func testImportRefusesOtherTypesLargeFilesAndUnreadableText() throws {
        XCTAssertThrowsError(try store.add(from: file("donnees.json", "{}"))) {
            XCTAssertEqual($0 as? ResearchReportStore.ImportError, .unsupportedType)
        }
        let large = inbox.appendingPathComponent("gros.txt")
        try Data(count: ResearchReportStore.maxBytes + 1).write(to: large)
        XCTAssertThrowsError(try store.add(from: large)) {
            XCTAssertEqual($0 as? ResearchReportStore.ImportError, .tooLarge)
        }
        let broken = inbox.appendingPathComponent("casse.md")
        try Data([0xFF, 0xFE, 0xC3, 0x28]).write(to: broken)
        XCTAssertThrowsError(try store.add(from: broken)) {
            XCTAssertEqual($0 as? ResearchReportStore.ImportError, .unreadable)
        }
        XCTAssertThrowsError(try store.add(from: inbox.appendingPathComponent("absent.md"))) {
            XCTAssertEqual($0 as? ResearchReportStore.ImportError, .unreadable)
        }
        XCTAssertEqual(store.count, 0)
    }

    func testPdfIsKeptAsItIs() throws {
        let source = inbox.appendingPathComponent("bilan.PDF")
        try Data("%PDF-1.4 fictif".utf8).write(to: source)
        let report = try store.add(from: source)
        XCTAssertEqual(report.kind, .pdf)
        XCTAssertEqual(report.title, "bilan")
        XCTAssertNil(store.text(of: report))
        XCTAssertEqual(try Data(contentsOf: store.url(of: report)), Data("%PDF-1.4 fictif".utf8))
    }

    func testHiddenNameIsMadeVisible() throws {
        let report = try store.add(from: file(".cache.md", "# Caché"))
        XCTAssertEqual(report.id, "cache.md")
    }

    func testListIsNewestFirstAndIgnoresOtherFiles() throws {
        _ = try store.add(from: file("ancien.md", "---\ngenere: 2026-01-03T08:00:00+01:00\n---\nTexte"))
        _ = try store.add(from: file("recent.md", "---\ngenere: 2026-01-10T08:00:00+01:00\n---\nTexte"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("autre.json"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("dossier.md"), withIntermediateDirectories: true)
        XCTAssertEqual(store.reports().map(\.id), ["recent.md", "ancien.md"])
        XCTAssertEqual(store.count, 2)
    }

    func testRemoveTakesOnlyThatReportAway() throws {
        let kept = try store.add(from: file("garde.md", "# Gardé"))
        let removed = try store.add(from: file("retire.md", "# Retiré"))
        try store.remove(removed)
        XCTAssertEqual(store.reports().map(\.id), [kept.id])
        XCTAssertNil(store.text(of: removed))
    }

    // MARK: Phrases

    func testFreshnessSaysHowOldTheDataIs() throws {
        let report = try store.add(from: file("classement.md", complete))
        let through = date("2026-01-09T22:00:00+01:00")
        XCTAssertEqual(report.lagText(now: through.addingTimeInterval(3 * 3600)), "il y a 3 h")
        XCTAssertEqual(report.lagText(now: through.addingTimeInterval(30 * 60)), "il y a moins d’une heure")
        XCTAssertEqual(report.lagText(now: through.addingTimeInterval(26 * 3600)), "il y a 1 jour")
        XCTAssertEqual(report.lagText(now: through.addingTimeInterval(4 * 86400 + 3600)), "il y a 4 jours")
        XCTAssertNil(report.lagText(now: through.addingTimeInterval(-3600)))
    }

    func testReportWithoutDatesSaysSo() throws {
        let report = try store.add(from: file("simple.txt", "Texte seul."))
        XCTAssertNil(report.lagText(now: Date()))
        XCTAssertEqual(report.generatedText, "Date du calcul non indiquée")
        XCTAssertEqual(report.sourceText, "Provenance non indiquée")
        XCTAssertEqual(report.dataThroughText(now: Date()), "Dernière donnée prise en compte non indiquée")
    }

    func testDatedReportSaysWhenItWasComputed() throws {
        let report = try store.add(from: file("classement.md", complete))
        XCTAssertEqual(report.generatedText, "Calculé le " + ResearchReport.dayTime(date("2026-01-10T03:40:00+01:00")))
        XCTAssertEqual(report.sourceText, "Mac, banc de détection des repas")
        let through = date("2026-01-09T22:00:00+01:00")
        XCTAssertEqual(report.dataThroughText(now: through.addingTimeInterval(2 * 86400)),
                       "Données jusqu’au " + ResearchReport.dayTime(through) + " (il y a 2 jours)")
        XCTAssertEqual(report.dataThroughText(now: through.addingTimeInterval(-60)),
                       "Données jusqu’au " + ResearchReport.dayTime(through))
    }

    func testDayTimeIsWrittenTheFrenchWay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let moment = calendar.date(from: DateComponents(year: 2026, month: 1, day: 9, hour: 22, minute: 5))!
        XCTAssertEqual(ResearchReport.dayTime(moment, timeZone: calendar.timeZone), "09/01/2026 à 22 h 05")
    }

    func testImportErrorsSayWhatHappened() {
        XCTAssertEqual(ResearchReportStore.ImportError.unsupportedType.message,
                       "Ce fichier n’est pas un rapport : seuls les fichiers texte (.md, .txt) et PDF sont acceptés.")
        XCTAssertEqual(ResearchReportStore.ImportError.tooLarge.message, "Ce rapport dépasse 5 Mo : il n’a pas été copié.")
        XCTAssertEqual(ResearchReportStore.ImportError.unreadable.message, "Ce fichier est illisible : il n’a pas été copié.")
    }
}
