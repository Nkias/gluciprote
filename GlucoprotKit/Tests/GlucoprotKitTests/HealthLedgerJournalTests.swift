import XCTest
@testable import GlucoprotKit

/// Journal d'ajouts du registre Santé : aucune confirmation perdue, même après un arrêt brutal.
final class HealthLedgerJournalTests: XCTestCase {
    private var folder: URL!
    private var main: URL { folder.appendingPathComponent("health-ledger.json") }
    private var journal: URL { AppendJournal.url(for: main) }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func record(_ id: String, value: Double = 100) -> HealthRecord {
        HealthRecord(syncID: id, fingerprint: Int(value), kind: .glucose, value: value, start: t0, end: t0)
    }

    private func load() -> HealthLedger? { HealthLedger.load(from: main, defaults: nil) }
    private func bytes(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }

    /// Confirme `op` en mémoire puis l'inscrit, comme `HealthSync.write`.
    @discardableResult
    private func confirm(_ op: HealthOp, _ id: String, in ledger: inout HealthLedger) -> Bool {
        ledger.confirm(op, source: .inLoop)
        return ledger.persist([id], to: main)
    }

    private func seeded(_ count: Int = 3) -> HealthLedger {
        var ledger = HealthLedger()
        for index in 0..<count { ledger.confirm(.save(record("glucose-\(index)"), version: 1), source: .inLoop) }
        XCTAssertTrue(ledger.save(to: main))
        return ledger
    }

    /// Fichier principal inchangé ; le registre relu est le même qu'avec la réécriture complète d'avant.
    func testAppendsMatchFullRewrite() {
        var ledger = seeded()
        let before = bytes(main)
        confirm(.save(record("glucose-new"), version: 1), "glucose-new", in: &ledger)
        confirm(.replace(record("glucose-1", value: 120), version: 2), "glucose-1", in: &ledger)
        confirm(.delete(syncID: "glucose-2", kind: .glucose), "glucose-2", in: &ledger)
        XCTAssertEqual(bytes(main), before)

        let full = folder.appendingPathComponent("full/health-ledger.json")
        XCTAssertTrue(ledger.save(to: full))
        let old = HealthLedger.load(from: full, defaults: nil)
        XCTAssertEqual(load()?.entries, old?.entries)
        XCTAssertEqual(load()?.lastWritten, old?.lastWritten)
        XCTAssertEqual(load()?.activation, old?.activation)
    }

    /// Fichier d'avant, sans journal : lu tel quel, sans réécriture.
    func testOldFileAloneIsReadWithoutMigration() throws {
        let json = #"{"entries":{"a":{"fingerprint":1,"version":2,"source":"inLoop","kind":"glucose"}}}"#
        try Data(json.utf8).write(to: main)
        XCTAssertEqual(load()?.entries["a"]?.version, 2)
        XCTAssertEqual(bytes(main), Data(json.utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    /// Arrêt au milieu d'une ligne : elle est ignorée, les précédentes et les suivantes sont gardées.
    func testTruncatedLastLine() throws {
        var ledger = seeded()
        confirm(.save(record("a"), version: 1), "a", in: &ledger)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"coup"#.utf8))
        try handle.close()
        XCTAssertEqual(load()?.entries, ledger.entries)
        confirm(.save(record("b"), version: 1), "b", in: &ledger)
        XCTAssertEqual(load()?.entries, ledger.entries)
    }

    /// Arrêt entre l'écriture du fichier principal et la remise à zéro du journal.
    func testStopBetweenMainWriteAndJournalReset() throws {
        var ledger = seeded()
        confirm(.save(record("a"), version: 1), "a", in: &ledger)
        confirm(.delete(syncID: "glucose-0", kind: .glucose), "glucose-0", in: &ledger)
        let kept = bytes(journal)
        XCTAssertTrue(HealthLedger.update(main))
        XCTAssertTrue(bytes(journal).isEmpty)
        try kept.write(to: journal) // le journal n'a pas eu le temps d'être vidé
        XCTAssertEqual(load()?.entries, ledger.entries)
        XCTAssertTrue(HealthLedger.update(main))
        XCTAssertEqual(load()?.entries, ledger.entries)
    }

    /// Fichier principal impossible à écrire : le journal n'est pas vidé.
    func testFailedMainWriteKeepsJournal() throws {
        var ledger = seeded()
        confirm(.save(record("a"), version: 1), "a", in: &ledger)
        let kept = bytes(journal)
        // Dossier en lecture seule : l'écriture atomique échoue, l'ajout au journal existant reste possible.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertFalse(HealthLedger.update(main))
        XCTAssertEqual(bytes(journal), kept)
        XCTAssertEqual(load()?.entries, ledger.entries)
    }

    /// Ajout au journal impossible : le fichier complet est réécrit ; si tout échoue, `persist` le dit.
    func testFailedAppendFallsBackToFullWrite() throws {
        var ledger = seeded()
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        XCTAssertTrue(confirm(.save(record("a"), version: 1), "a", in: &ledger))
        try FileManager.default.removeItem(at: journal)
        XCTAssertEqual(load()?.entries, ledger.entries)

        let file = folder.appendingPathComponent("fichier")
        try Data().write(to: file)
        XCTAssertFalse(ledger.persist(["a"], to: file.appendingPathComponent("health-ledger.json")))
    }

    /// Deux apps, chacune avec sa copie en mémoire : ni les ajouts ni la compaction n'effacent ceux de l'autre.
    func testTwoInstances() {
        var loop = seeded()
        var app = loop
        confirm(.save(record("loop"), version: 1), "loop", in: &loop)
        confirm(.save(record("app"), version: 1), "app", in: &app)
        XCTAssertTrue(HealthLedger.update(main))
        confirm(.delete(syncID: "glucose-0", kind: .glucose), "glucose-0", in: &app)
        XCTAssertEqual(Set(load()!.entries.keys), ["glucose-1", "glucose-2", "loop", "app"])
    }

    func testConcurrentAppendsAndCompactions() {
        let base = seeded()
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            var mine = base
            mine.confirm(.save(record("c-\(index)"), version: 1), source: .inLoop)
            XCTAssertTrue(mine.persist(["c-\(index)"], to: main))
            if index % 7 == 0 { XCTAssertTrue(HealthLedger.update(main)) }
        }
        XCTAssertEqual(load()?.entries.count, 103)
    }

    /// Compaction une fois par jour ou au seuil ; elle oublie les entrées de plus de 35 jours.
    func testCompactionDailyOrAtThreshold() throws {
        var ledger = seeded()
        confirm(.save(record("a"), version: 1), "a", in: &ledger)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: main.path)
        HealthLedger.compactIfNeeded(main, now: t0)
        XCTAssertFalse(bytes(journal).isEmpty)
        HealthLedger.compactIfNeeded(main, now: t0 + 40 * 86_400)
        XCTAssertTrue(bytes(journal).isEmpty)
        XCTAssertEqual(load()?.entries, [:])

        try Data(repeating: 0x0A, count: AppendJournal.compactionThreshold).write(to: journal)
        HealthLedger.compactIfNeeded(main)
        XCTAssertTrue(bytes(journal).isEmpty)
    }

    func testMustRewriteOnlyForAdoptionOrEmptiedLedger() {
        let mine = HealthLedger(entries: ["a": .init(fingerprint: 1, version: 1, source: .inLoop, kind: .glucose, start: t0)])
        let other = HealthLedger(entries: ["a": .init(fingerprint: 1, version: 1, source: .standalone, kind: .glucose, start: t0)])
        XCTAssertFalse(HealthSync.mustRewrite(saved: nil, prepared: HealthLedger(), source: .inLoop))
        XCTAssertFalse(HealthSync.mustRewrite(saved: mine, prepared: mine, source: .inLoop))
        XCTAssertFalse(HealthSync.mustRewrite(saved: other, prepared: other, source: .standalone))
        XCTAssertTrue(HealthSync.mustRewrite(saved: other, prepared: mine, source: .inLoop))
        XCTAssertTrue(HealthSync.mustRewrite(saved: mine, prepared: HealthLedger(), source: .inLoop))
    }

    /// Octets écrits pour une journée (288 glycémies) sur un registre fictif d'environ 4,8 Mo.
    func testBytesWrittenPerDay() throws {
        var ledger = HealthLedger()
        for index in 0..<30_000 {
            ledger.confirm(.save(record("glucose-\(1_800_000_000 + index * 300)"), version: 1), source: .inLoop)
        }
        XCTAssertTrue(ledger.save(to: main))
        let size = bytes(main).count
        for index in 0..<288 {
            let id = "glucose-\(1_900_000_000 + index * 300)"
            confirm(.save(record(id), version: 1), id, in: &ledger)
        }
        let appended = bytes(journal).count
        // Avant : deux réécritures complètes par glycémie (oubli des vieilles entrées, puis confirmation).
        let old = 288 * 2 * size
        let new = appended + size // plus la compaction du jour
        print("MESURE registre=\(size) avant=\(old) apres=\(new) journal=\(appended)")
        XCTAssertLessThan(new, old / 100)
    }
}
