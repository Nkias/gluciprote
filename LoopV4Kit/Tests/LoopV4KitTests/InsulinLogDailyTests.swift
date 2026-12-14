import XCTest
@testable import LoopV4Kit

/// Journal de l'insuline en fichiers par jour (v98, tâche 7) : ajout seul, migration de l'ancien fichier.
final class InsulinLogDailyTests: XCTestCase {
    private var dir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("insulin-daily-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var legacyURL: URL { dir.appendingPathComponent("insulin-log.json") }
    private func open() -> InsulinLog { InsulinLog(fileURL: legacyURL, actions: LoopActionLog(fileURL: nil)) }
    private func bolus(_ id: String, daysAgo: Double, units: Double = 1) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: t0.addingTimeInterval(-daysAgo * 86400), kind: .bolus, units: units, declared: false)
    }
    private func dayFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("insulin-log").path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }.sorted()
    }

    /// Une modification (même `id`) est une ligne de plus, jamais une réécriture du fichier.
    func testInsulinEditIsAppendedNotRewritten() throws {
        let log = open()
        var temp = InsulinLogEntry(id: "tb", date: t0, end: t0.addingTimeInterval(600), kind: .tempBasal, rate: 0.5, declared: false)
        log.merge([temp], windowStart: t0.addingTimeInterval(-3600), now: t0.addingTimeInterval(600))
        JournalWriter.shared.flush()
        let file = dir.appendingPathComponent("insulin-log").appendingPathComponent(dayFiles()[0])
        let first = try Data(contentsOf: file)
        temp.end = t0.addingTimeInterval(1800)
        log.merge([temp], windowStart: t0.addingTimeInterval(-3600), now: t0.addingTimeInterval(1800))
        JournalWriter.shared.flush()
        let second = try Data(contentsOf: file)
        XCTAssertTrue(second.starts(with: first), "les anciennes lignes ne bougent pas")
        let lines = String(decoding: second, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"add\"") && lines[1].contains("\"edit\""))
        XCTAssertEqual(open().entries.map(\.id), ["tb"])
        XCTAssertEqual(open().entries.first?.end, t0.addingTimeInterval(1800))
    }

    /// Ancien format de l'utilisateur : relu, converti, ancien fichier gardé en `.ancien` seulement après vérification.
    func testInsulinMigrationKeepsOldFileUntilVerified() throws {
        var entries = (0..<40).map { bolus("b\($0)", daysAgo: Double($0) * 3, units: Double($0) / 4 + 0.5) }
        entries.append(InsulinLogEntry(id: "sus", date: t0, end: t0.addingTimeInterval(900), kind: .suspend, declared: true,
                                       removedFromLoop: t0.addingTimeInterval(3600), simulator: true))
        let exported = t0.addingTimeInterval(-30 * 86400)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(InsulinLog.FileContent(entries: entries, exportedThrough: exported))
        try original.write(to: legacyURL)

        // 1) Conversion qui échoue à la vérification : rien n'est perdu, l'ancien fichier reste en place.
        let broken = open()
        broken.dropLineInMigrationForTests = true
        XCTAssertTrue(broken.entries.isEmpty)
        XCTAssertNotNil(broken.lastSaveError)
        XCTAssertEqual(try Data(contentsOf: legacyURL), original, "ancien fichier intact")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.appendingPathExtension("ancien").path))
        XCTAssertTrue(dayFiles().isEmpty, "fichiers de jour à moitié écrits retirés")

        // 2) Conversion vérifiée : mêmes doses, même date d'export, ancien fichier en `.ancien`.
        let log = open()
        XCTAssertEqual(log.entries.map(\.id).sorted(), entries.map(\.id).sorted())
        let expected = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for entry in log.entries { XCTAssertEqual(entry, expected[entry.id]) }
        XCTAssertEqual(log.exportedThrough, exported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertEqual(try Data(contentsOf: legacyURL.appendingPathExtension("ancien")), original)
        XCTAssertGreaterThan(dayFiles().count, 10)
        // Rouvert : même résultat, rien n'est reconverti.
        XCTAssertEqual(open().entries.count, entries.count)
    }

    func testRecentReturnsFourteenDays() {
        let log = open()
        let all = [bolus("hier", daysAgo: 1), bolus("j13", daysAgo: 13), bolus("j15", daysAgo: 15), bolus("j90", daysAgo: 90)]
        log.merge(all, windowStart: t0.addingTimeInterval(-100 * 86400), now: t0)
        JournalWriter.shared.flush()
        let reopened = open()
        XCTAssertEqual(reopened.recent(days: 14, now: t0).map(\.id), ["j13", "hier"])
        XCTAssertEqual(reopened.entries.count, 4)
    }

    /// L'écran du journal voit la même chose qu'avec l'ancien fichier unique (même contenu en mémoire seulement).
    func testEntriesUnchangedForLogScreen() {
        let memory = InsulinLog(fileURL: nil, actions: LoopActionLog(fileURL: nil))
        let file = open()
        var temp = InsulinLogEntry(id: "tb", date: t0, end: t0.addingTimeInterval(600), kind: .tempBasal, rate: 0.5, declared: false)
        for log in [memory, file] {
            log.merge([bolus("a", daysAgo: 2), bolus("b", daysAgo: 0.5), temp], windowStart: t0.addingTimeInterval(-3 * 86400), now: t0)
            temp.end = t0.addingTimeInterval(1800)
            log.merge([bolus("a", daysAgo: 2), temp], windowStart: t0.addingTimeInterval(-3600 * 20), now: t0.addingTimeInterval(1800))
            temp.end = t0.addingTimeInterval(600)
        }
        XCTAssertEqual(open().entries, memory.entries)
        XCTAssertEqual(file.entries, memory.entries)
        XCTAssertEqual(open().entries.first(where: { $0.id == "b" })?.removedFromLoop, t0.addingTimeInterval(1800))
        XCTAssertEqual(open().lastBolus(before: t0.addingTimeInterval(3600))?.id, "a", "« b » est effacée de Loop")
    }

    func testPurgeKeepsNewerLinesAndEditsOfKeptDoses() throws {
        let log = open()
        log.merge([bolus("old", daysAgo: 40), bolus("new", daysAgo: 1)], windowStart: t0.addingTimeInterval(-50 * 86400), now: t0)
        log.markExported(through: t0.addingTimeInterval(-10 * 86400))
        XCTAssertEqual(try log.purge(before: t0.addingTimeInterval(-20 * 86400)), 1)
        let reopened = open()
        XCTAssertEqual(reopened.entries.map(\.id), ["new"])
        XCTAssertEqual(reopened.exportedThrough, t0.addingTimeInterval(-10 * 86400))
    }
}

final class LoopActionLogDailyTests: XCTestCase {
    func testOldActionsFileMigratesAndIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("actions-daily-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        let list = (0..<30).map { i in
            LoopAction(date: t0.addingTimeInterval(Double(i) * 40_000), kind: .correction, mode: .semiClosed, simulated: i % 2 == 0,
                       units: Double(i) / 10, reason: "action \(i)")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(list)
        let url = dir.appendingPathComponent("actions.json")
        try original.write(to: url)

        let broken = LoopActionLog(fileURL: url)
        broken.dropLineInMigrationForTests = true
        XCTAssertTrue(broken.all.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), original)

        let log = LoopActionLog(fileURL: url)
        XCTAssertEqual(log.all.map(\.reason), list.map(\.reason))
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("ancien")), original)
        XCTAssertEqual(log.actions(onDayOf: t0, timeZone: TimeZone(identifier: "UTC")!).count, 1)
        log.append([LoopAction(date: t0.addingTimeInterval(100 * 40_000), kind: .blocked, mode: .closed, simulated: false, reason: "neuve")])
        XCTAssertEqual(LoopActionLog(fileURL: url).all.count, 31)
    }
}
