import XCTest
@testable import LoopV4Kit

final class JournalWriterTests: XCTestCase {
    func testAppendDoesNotBlockCaller() {
        // Journal factice bloqué 5 s : l'appelant reprend la main en moins de 50 ms.
        let writer = JournalWriter(sink: { _, _ in Thread.sleep(forTimeInterval: 5) })
        let start = Date()
        writer.append(Data("a".utf8), to: URL(fileURLWithPath: "/tmp/x"), journal: "test")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
    }

    func testWritesKeepOrder() {
        let lock = NSLock()
        var seen: [String] = []
        let writer = JournalWriter(sink: { data, _ in lock.withLock { seen.append(String(decoding: data, as: UTF8.self)) } })
        for i in 0..<200 { writer.append(Data("\(i)".utf8), to: URL(fileURLWithPath: "/tmp/x"), journal: "test") }
        writer.flush()
        XCTAssertEqual(seen, (0..<200).map(String.init))
    }

    func testWriteTimeIsMeasuredPerJournal() {
        let writer = JournalWriter(sink: { _, url in Thread.sleep(forTimeInterval: url.lastPathComponent == "lent" ? 0.2 : 0.0) })
        let start = Date().addingTimeInterval(-1)
        writer.append(Data("a".utf8), to: URL(fileURLWithPath: "/tmp/lent"), journal: "lent")
        writer.append(Data("b".utf8), to: URL(fileURLWithPath: "/tmp/vite"), journal: "vite")
        writer.flush()
        let seconds = writer.writeSeconds(since: start)
        XCTAssertGreaterThanOrEqual(seconds["lent"] ?? 0, 0.19)
        XCTAssertLessThan(seconds["vite"] ?? 1, 0.1)
        XCTAssertTrue(writer.writeSeconds(since: Date().addingTimeInterval(60)).isEmpty)
    }

    func testRealAppendWritesLines() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jw-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sous/j.jsonl")
        let writer = JournalWriter()
        writer.append(Data("un".utf8), to: url, journal: "t")
        writer.append(Data("deux".utf8), to: url, journal: "t")
        writer.flush()
        XCTAssertEqual(try String(contentsOf: url), "un\ndeux\n")
    }
}
