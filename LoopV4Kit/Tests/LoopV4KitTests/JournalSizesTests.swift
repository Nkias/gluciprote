import XCTest
@testable import LoopV4Kit

final class JournalSizesTests: XCTestCase {
    func testTotalSumsNestedFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sizes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sous/dossier"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_000).write(to: dir.appendingPathComponent("a.json"))
        try Data(repeating: 2, count: 2_000).write(to: dir.appendingPathComponent("sous/dossier/b.jsonl"))
        XCTAssertEqual(JournalSizes.total(of: [dir]), 3_000)
        XCTAssertEqual(JournalSizes.total(of: [dir.appendingPathComponent("absent")]), 0)
        XCTAssertEqual(JournalSizes.total(of: [dir, dir.appendingPathComponent("sous")]), 5_000)
    }

    func testTextUsesFrenchUnits() {
        XCTAssertEqual(JournalSizes.text(1_200_000_000), "1,2 Go")
        XCTAssertEqual(JournalSizes.text(340_000_000), "340 Mo")
        XCTAssertEqual(JournalSizes.text(12_000), "12 Ko")
        XCTAssertEqual(JournalSizes.text(800), "800 o")
        XCTAssertEqual(JournalSizes.text(0), "0 o")
        XCTAssertEqual(JournalSizes.text(2_500_000), "2,5 Mo")
    }
}
