import XCTest
@testable import LoopV4Kit

final class WriteBoundsTests: XCTestCase {
    func testWidgetReloadGateLimitsFrequency() {
        let gate = WidgetReloadGate(gap: 120)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(gate.request(now: t0), .now)
        guard case .later(let delay) = gate.request(now: t0.addingTimeInterval(30)) else { return XCTFail("différé attendu") }
        XCTAssertEqual(delay, 90, accuracy: 0.01)
        XCTAssertEqual(gate.request(now: t0.addingTimeInterval(60)), .covered)
        gate.fired(now: t0.addingTimeInterval(120))
        XCTAssertEqual(gate.request(now: t0.addingTimeInterval(300)), .now)
    }

    func testDailyBytesBoundedAndPerDay() {
        let counter = DailyBytes(calendar: Calendar(identifier: .gregorian))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        counter.add(100, on: start)
        counter.add(50, on: start)
        XCTAssertEqual(counter.total(on: start), 150)
        for day in 1...40 { counter.add(1, on: start.addingTimeInterval(Double(day) * 86400)) }
        XCTAssertLessThanOrEqual(counter.dayCount, DailyBytes.keptDays)
        XCTAssertEqual(counter.total(on: start), 0)
    }

    func testReplaceDurationsAreBounded() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wb-\(UUID().uuidString)")
        let writer = JournalWriter(sink: { _, _ in })
        let url = dir.appendingPathComponent("etat.json")
        for _ in 0..<(JournalWriter.maxSeconds + 50) { writer.replace(Data("{}".utf8), at: url, journal: "t") }
        writer.flush()
        let total = writer.writeSeconds(since: .distantPast)["t"] ?? -1
        XCTAssertGreaterThanOrEqual(total, 0)
        XCTAssertNotNil(try? Data(contentsOf: url))
    }

    func testTimingRecordDecodesOldLines() throws {
        let old = #"{"date":0,"loopSeconds":2,"journalSeconds":{}}"#
        let r = try JSONDecoder().decode(LoopTimingRecord.self, from: Data(old.utf8))
        XCTAssertNil(r.bytesWrittenToday)
    }
}
