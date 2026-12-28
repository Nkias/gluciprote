import XCTest
@testable import LoopV4Kit

final class PumpCheckJournalTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL { directory.appendingPathComponent("pump-check.json") }
    private let t0 = Date(timeIntervalSince1970: 1_765_000_000)
    private let tz = TimeZone(identifier: "Europe/Paris")!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pump-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func entry(_ id: String, detectedAt: Date, status: PumpCheckEntry.Status = .observed,
                       deliverAt: Date? = nil) -> PumpCheckEntry {
        let d = PumpCheckDiscrepancy(id: id, kind: .bolus, direction: .more, start: detectedAt, loopUnits: 1, pumpUnits: 2,
                                     patchId: 12, sequence: 3)
        return PumpCheckEntry(discrepancy: d, detectedAt: detectedAt, action: .observeOnly, status: status,
                              noticeText: "texte", deliverAt: deliverAt ?? detectedAt)
    }

    func testJournalAddIsIdempotent() {
        let journal = PumpCheckJournal(fileURL: fileURL)
        let first = journal.add([entry("a", detectedAt: t0)])
        let second = journal.add([entry("a", detectedAt: t0), entry("b", detectedAt: t0)])
        XCTAssertEqual(first.map(\.id), ["a"])
        XCTAssertEqual(second.map(\.id), ["b"])
        XCTAssertEqual(journal.entries.map(\.id), ["a", "b"])
        // Relu depuis le fichier par une autre instance.
        XCTAssertEqual(PumpCheckJournal(fileURL: fileURL).entries.count, 2)
    }

    func testNoteReadSetsStartOnceAndAccumulatesPatches() {
        let journal = PumpCheckJournal(fileURL: fileURL)
        let result = PumpCheckResult(discrepancies: [], concordant: [], matchedPatches: [11], clockOffset: nil, clockSkewed: false)
        journal.noteRead(result, now: t0)
        journal.noteRead(PumpCheckResult(discrepancies: [], concordant: [], matchedPatches: [12], clockOffset: nil, clockSkewed: false),
                         now: t0.addingTimeInterval(3_600))
        XCTAssertEqual(journal.startedAt, t0)
        XCTAssertEqual(journal.matchedPatches, [11, 12])
        XCTAssertEqual(journal.lastSuccessfulCheck, t0.addingTimeInterval(3_600))
        journal.restartObservation(now: t0.addingTimeInterval(86_400))
        XCTAssertEqual(journal.startedAt, t0.addingTimeInterval(86_400))
    }

    func testUpdateAndDueNotices() {
        let journal = PumpCheckJournal(fileURL: fileURL)
        journal.add([entry("a", detectedAt: t0, deliverAt: t0), entry("b", detectedAt: t0, deliverAt: t0.addingTimeInterval(7_200))])
        XCTAssertEqual(journal.dueNotices(now: t0.addingTimeInterval(60)).map(\.id), ["a"])
        journal.update(id: "a") { $0.notifiedAt = t0.addingTimeInterval(60) }
        XCTAssertTrue(journal.dueNotices(now: t0.addingTimeInterval(60)).isEmpty)
        XCTAssertEqual(journal.dueNotices(now: t0.addingTimeInterval(7_300)).map(\.id), ["b"])
    }

    func testDueCorrectionsWaitForSixAtNight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let night = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 2, minute: 30))!
        let six = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 6))!
        let journal = PumpCheckJournal(fileURL: fileURL)
        journal.add([entry("a", detectedAt: night, status: .awaitingConfirmation)])
        journal.update(id: "a") { $0.status = .confirmed; $0.confirmedAt = night }
        XCTAssertTrue(journal.dueCorrections(now: night.addingTimeInterval(600), timeZone: tz).isEmpty)
        XCTAssertEqual(journal.dueCorrections(now: six, timeZone: tz).map(\.id), ["a"])
        journal.update(id: "a") { $0.appliedAt = six }
        XCTAssertTrue(journal.dueCorrections(now: six.addingTimeInterval(60), timeZone: tz).isEmpty)
    }

    func testJournalPurgesAfterOneYear() {
        let journal = PumpCheckJournal(fileURL: fileURL)
        journal.add([entry("old", detectedAt: t0), entry("recent", detectedAt: t0.addingTimeInterval(300 * 86_400))])
        let later = t0.addingTimeInterval(366 * 86_400)
        journal.noteRead(PumpCheckResult(discrepancies: [], concordant: [], matchedPatches: [], clockOffset: nil, clockSkewed: false),
                         now: later)
        XCTAssertEqual(journal.entries.map(\.id), ["recent"])
        XCTAssertEqual(PumpCheckJournal.retentionDays, 365)
    }

    func testUnreadableJournalSetAside() throws {
        try Data("pas du json".utf8).write(to: fileURL)
        let journal = PumpCheckJournal(fileURL: fileURL)
        XCTAssertTrue(journal.entries.isEmpty)
        journal.add([entry("a", detectedAt: t0)])
        XCTAssertEqual(journal.entries.map(\.id), ["a"])
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let aside = try XCTUnwrap(files.first { $0.contains("illisible") })
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(aside), encoding: .utf8), "pas du json")
    }

    /// (V104) Écriture atomique : le numéro de fichier change à chaque écriture, et seulement là.
    private func fileNumber() throws -> UInt64 {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: fileURL.path)[.systemFileNumber] as? UInt64)
    }

    func testUnchangedStateIsNotRewritten() throws {
        let journal = PumpCheckJournal(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_765_000_000.123456)
        let result = PumpCheckResult(discrepancies: [], concordant: [], matchedPatches: [11, 12, 13], clockOffset: nil, clockSkewed: false)
        journal.noteRead(result, now: now)
        journal.add([entry("a", detectedAt: now)])
        let number = try fileNumber()
        journal.noteRead(result, now: now)
        XCTAssertTrue(journal.add([entry("a", detectedAt: now)]).isEmpty)
        journal.update(id: "inconnu") { $0.notifiedAt = now }
        XCTAssertEqual(try fileNumber(), number)
        journal.update(id: "a") { $0.notifiedAt = now }
        XCTAssertNotEqual(try fileNumber(), number)
        XCTAssertEqual(PumpCheckJournal(fileURL: fileURL).entries.first?.notifiedAt, now)
    }

    func testUnreadableFileIsRewrittenEvenWithoutChange() throws {
        try Data("abîmé".utf8).write(to: fileURL)
        PumpCheckJournal(fileURL: fileURL).update(id: "inconnu") { _ in }
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)))
        let copies = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("illisible-") }
        XCTAssertEqual(copies.count, 1)
    }

    /// Format V103 : clés dans un ordre quelconque.
    func testV103FileStillDecodes() throws {
        try Data(#"{"matchedPatches":[12,11],"startedAt":1765000000,"entries":[],"lastSuccessfulCheck":1765003600}"#.utf8)
            .write(to: fileURL)
        let journal = PumpCheckJournal(fileURL: fileURL)
        XCTAssertEqual(journal.matchedPatches, [11, 12])
        XCTAssertEqual(journal.startedAt, t0)
        XCTAssertEqual(journal.lastSuccessfulCheck, t0.addingTimeInterval(3_600))
    }
}
