import XCTest
@testable import LoopV4Kit

final class DailyJournalTests: XCTestCase {
    struct Row: Codable, Equatable { var date: Date; var text: String }

    private var dir: URL!
    private let day0 = Date(timeIntervalSince1970: 1_790_000_000)   // 2026-09-21 UTC

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("daily-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func journal(retention: Double? = nil) -> DailyJournal<Row> {
        DailyJournal(directory: dir, prefix: "t", retentionDays: retention, dateOf: { $0.date })
    }

    func testAppendWritesOnlyTodayFile() throws {
        let j = journal()
        j.append(Row(date: day0, text: "a"), now: day0)
        j.append(Row(date: day0.addingTimeInterval(60), text: "b"), now: day0.addingTimeInterval(60))
        JournalWriter.shared.flush()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["t-2026-09-21.jsonl"])
        // Un jour de plus : un second fichier, le premier n'est pas touché.
        let before = try Data(contentsOf: j.fileURL(for: day0))
        j.append(Row(date: day0.addingTimeInterval(86400), text: "c"), now: day0.addingTimeInterval(86400))
        JournalWriter.shared.flush()
        XCTAssertEqual(try Data(contentsOf: j.fileURL(for: day0)), before)
        XCTAssertEqual(j.files().count, 2)
    }

    func testLinesAcrossDays() {
        let j = journal()
        for i in 0..<5 {
            let d = day0.addingTimeInterval(Double(i) * 86400)
            j.append(Row(date: d, text: "j\(i)"), now: d)
        }
        XCTAssertEqual(j.lines(from: day0.addingTimeInterval(86400), to: day0.addingTimeInterval(3 * 86400 + 100)).map(\.text),
                       ["j1", "j2", "j3"])
        XCTAssertEqual(j.allLines().count, 5)
        XCTAssertEqual(j.lastFiles(2).map(\.text), ["j3", "j4"])
    }

    func testPurgeByAge() {
        let j = journal(retention: 10)
        for i in 0..<30 {
            let d = day0.addingTimeInterval(Double(i) * 86400)
            j.append(Row(date: d, text: "j\(i)"), now: d)
        }
        let now = day0.addingTimeInterval(29 * 86400)
        XCTAssertGreaterThan(j.purge(now: now), 0)
        let kept = j.allLines().map(\.text)
        XCTAssertEqual(kept.first, "j19")
        XCTAssertEqual(kept.last, "j29")
        XCTAssertEqual(kept.count, 11)
    }

    func testBrokenLineIsSkippedAndNeverContaminatesNext() throws {
        let j = journal()
        j.append(Row(date: day0, text: "a"), now: day0)
        JournalWriter.shared.flush()
        // Écriture coupée : une ligne sans saut de ligne final.
        let handle = try FileHandle(forWritingTo: j.fileURL(for: day0))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"date\":".utf8))
        try handle.close()
        j.append(Row(date: day0, text: "b"), now: day0)
        XCTAssertEqual(j.allLines().map(\.text), ["a", "b"])
    }

    func testInsaneDateFallsOnBoundaryFile() {
        let j = journal()
        j.append(Row(date: Date(timeIntervalSinceReferenceDate: 1e300), text: "x"), now: Date(timeIntervalSinceReferenceDate: 1e300))
        JournalWriter.shared.flush()
        XCTAssertEqual(j.files().count, 1)
    }
}
