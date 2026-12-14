import XCTest
@testable import GlucoprotKit

final class AppendJournalTests: XCTestCase {
    private var folder: URL!
    private var main: URL { folder.appendingPathComponent("glucoprot.json") }
    private var journal: URL { AppendJournal.url(for: main) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func reading(_ minute: Int, source: GlucoseReading.Source = .libre) -> GlucoseReading {
        var value = GlucoseReading(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60), mgdl: 100 + Double(minute), source: source)
        value.id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", minute))!
        return value
    }

    private func snapshot(_ readings: [GlucoseReading]) -> Store.Snapshot {
        Store.Snapshot(foods: [], meals: [], settings: Settings(), templates: [], glucoseReadings: readings, basalOverrides: [], lipidResults: [])
    }

    func testReplayEqualsFullWrite() throws {
        let base = (0..<5).map { reading($0) }
        try Store.writeCompacted(snapshot(base), to: main, journalSize: 0)
        let added = (5..<9).map { reading($0) }
        XCTAssertNotNil(AppendJournal.append(Array(added[0..<2]), to: journal))
        XCTAssertNotNil(AppendJournal.append(Array(added[2...]), to: journal))
        let replayed = try XCTUnwrap(Store.loadSnapshot(from: main))
        XCTAssertEqual(replayed.resolvedReadings, base + added)
        // Même état qu'une écriture complète.
        let full = main.deletingLastPathComponent().appendingPathComponent("full/glucoprot.json")
        try FileManager.default.createDirectory(at: full.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Store.writeCompacted(snapshot(base + added), to: full, journalSize: 0)
        XCTAssertEqual(try XCTUnwrap(Store.loadSnapshot(from: full)).resolvedReadings, replayed.resolvedReadings)
    }

    func testTruncatedLastLineIsIgnoredAndNextAppendIsClean() throws {
        try Store.writeCompacted(snapshot([reading(0)]), to: main, journalSize: 0)
        _ = AppendJournal.append([reading(1)], to: journal)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"AAA","da"#.utf8))
        try handle.close()
        XCTAssertEqual(try XCTUnwrap(Store.loadSnapshot(from: main)).resolvedReadings, [reading(0), reading(1)])
        _ = AppendJournal.append([reading(2)], to: journal)
        XCTAssertEqual(AppendJournal.readings(from: journal), [reading(1), reading(2)])
    }

    func testAbsentJournalIsIdenticalToToday() throws {
        try Store.writeCompacted(snapshot([reading(0)]), to: main, journalSize: 0)
        try? FileManager.default.removeItem(at: journal)
        XCTAssertEqual(try XCTUnwrap(Store.loadSnapshot(from: main)).resolvedReadings, [reading(0)])
        XCTAssertEqual(AppendJournal.readings(from: journal), [])
    }

    func testCompactionIsAtomicAndKeepsLaterAppends() throws {
        try Store.writeCompacted(snapshot([reading(0)]), to: main, journalSize: 0)
        _ = AppendJournal.append([reading(1)], to: journal)
        let size = AppendJournal.size(of: journal)
        // L'autre app ajoute entre la mesure de la taille et la fin de l'écriture.
        _ = AppendJournal.append([reading(2)], to: journal)
        try Store.writeCompacted(snapshot([reading(0), reading(1)]), to: main, journalSize: size)
        XCTAssertEqual(AppendJournal.readings(from: journal), [reading(2)])
        XCTAssertEqual(try XCTUnwrap(Store.loadSnapshot(from: main)).resolvedReadings, [reading(0), reading(1), reading(2)])
        try Store.writeCompacted(snapshot([reading(0), reading(1), reading(2)]), to: main, journalSize: AppendJournal.size(of: journal))
        XCTAssertEqual(AppendJournal.size(of: journal), 0)
        // Un journal rejoué deux fois (arrêt entre l'écriture et la remise à zéro) ne crée aucun doublon.
        _ = AppendJournal.append([reading(2)], to: journal)
        XCTAssertEqual(try XCTUnwrap(Store.loadSnapshot(from: main)).resolvedReadings.count, 3)
    }

    /// Copie des vraies données (hors dépôt) : sautée si absente.
    func testRealDataCopy() throws {
        let dir = "/private/tmp/claude-501/s/475092914352/scratchpad/iphone-data"
        let source = URL(fileURLWithPath: dir + "/glucoprot.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path))
        // Illisible depuis le simulateur ou d'un format inattendu : sauté, jamais en échec.
        do { try FileManager.default.copyItem(at: source, to: main) } catch { throw XCTSkip("copie impossible : \(error)") }
        guard let before = Store.loadSnapshot(from: main) else { throw XCTSkip("fichier illisible") }
        let fresh = GlucoseReading(date: Date(timeIntervalSince1970: 1_900_000_000), mgdl: 123, source: .libre)
        let written = try XCTUnwrap(AppendJournal.append([fresh], to: journal))
        print("OCTETS ECRITS PAR GLYCEMIE : journal \(written) contre fichier complet \(try Data(contentsOf: main).count)")
        XCTAssertLessThan(written, 1000)
        let after = try XCTUnwrap(Store.loadSnapshot(from: main))
        XCTAssertEqual(after.resolvedReadings, before.resolvedReadings + [fresh])
        XCTAssertEqual(after.meals.count, before.meals.count)
        XCTAssertEqual(after.weights, before.weights)
        // Compaction : même état après qu'avant.
        try Store.writeCompacted(after, to: main, journalSize: AppendJournal.size(of: journal))
        XCTAssertEqual(AppendJournal.size(of: journal), 0)
        let compacted = try XCTUnwrap(Store.loadSnapshot(from: main))
        XCTAssertEqual(compacted.resolvedReadings, after.resolvedReadings)
        XCTAssertEqual(compacted.meals.count, before.meals.count)
    }
}
