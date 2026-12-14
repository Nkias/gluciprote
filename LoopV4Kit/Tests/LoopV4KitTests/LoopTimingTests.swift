import XCTest
@testable import LoopV4Kit

final class LoopTimingTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private func date(_ h: Int, _ m: Int = 0, day: Int = 7) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }
    private func timing() -> LoopTiming { LoopTiming(fileURL: nil, timeZone: paris) }

    func testResourceFieldsRoundTrip() throws {
        let record = LoopTimingRecord(date: date(14), loopSeconds: 2, memoryFootprintBytes: 123_456_789, cpuSeconds: 42.5)
        let decoded = try JSONDecoder().decode(LoopTimingRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(decoded.memoryFootprintBytes, 123_456_789)
        XCTAssertEqual(decoded.cpuSeconds, 42.5)
    }

    func testOldLineWithoutResourceFieldsDecodes() throws {
        let line = #"{"date":787000000,"loopSeconds":3.5,"journalSeconds":{"insulin":1}}"#
        let decoded = try JSONDecoder().decode(LoopTimingRecord.self, from: Data(line.utf8))
        XCTAssertEqual(decoded.loopSeconds, 3.5)
        XCTAssertNil(decoded.memoryFootprintBytes)
        XCTAssertNil(decoded.cpuSeconds)
    }

    func testProcessResourcesReadIsFast() {
        let start = Date()
        for _ in 0..<100 {
            XCTAssertNotNil(ProcessResources.memoryFootprintBytes())
            XCTAssertNotNil(ProcessResources.cpuSeconds())
        }
        XCTAssertLessThan(Date().timeIntervalSince(start) / 100, 0.010)
    }

    func testLoopOverTenSecondsAlerts() {
        let t = timing()
        let slow = LoopTimingRecord(date: date(14), loopSeconds: 14, journalSeconds: ["insulin": 6, "actions": 3])
        XCTAssertEqual(t.alert(for: slow, now: date(14)), "La boucle a pris 14 s, dont 9 s pour les journaux.")
        XCTAssertNil(timing().alert(for: LoopTimingRecord(date: date(14), loopSeconds: 10), now: date(14)))
        XCTAssertNil(timing().alert(for: LoopTimingRecord(date: date(14), loopSeconds: 3), now: date(14)))
    }

    func testAlertAtMostOncePerHour() {
        let t = timing()
        let slow = LoopTimingRecord(date: date(14), loopSeconds: 14)
        XCTAssertNotNil(t.alert(for: slow, now: date(14)))
        XCTAssertNil(t.alert(for: slow, now: date(14, 30)))
        XCTAssertNotNil(t.alert(for: slow, now: date(15, 1)))
    }

    func testNightAlertWaitsForSix() {
        let t = timing()
        let slow = LoopTimingRecord(date: date(3), loopSeconds: 20, journalSeconds: ["x": 12])
        XCTAssertNil(t.alert(for: slow, now: date(3)))
        XCTAssertNotNil(t.wallText(for: slow))
        XCTAssertNil(t.alert(for: LoopTimingRecord(date: date(5, 55), loopSeconds: 2), now: date(5, 55)))
        XCTAssertEqual(t.alert(for: LoopTimingRecord(date: date(6, 5), loopSeconds: 2), now: date(6, 5)),
                       "La boucle a pris 20 s, dont 12 s pour les journaux.")
        XCTAssertNil(t.alert(for: LoopTimingRecord(date: date(6, 10), loopSeconds: 2), now: date(6, 10)))
    }

    func testSummaryMedianAndMax() {
        let t = timing()
        for (i, s) in [2.0, 4, 3, 30, 5].enumerated() {
            t.record(LoopTimingRecord(date: date(10, i), loopSeconds: s))
        }
        t.record(LoopTimingRecord(date: date(10, 0, day: 1), loopSeconds: 99))   // hors des 7 jours
        let s = t.summary(days: 7, now: date(12, day: 9))
        XCTAssertEqual(s.median, 4)
        XCTAssertEqual(s.max, 30)
        XCTAssertEqual(timing().summary(days: 7, now: date(12)).max, 0)
    }

    func testRecordsSurviveRelaunch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lt-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = JournalWriter()
        let t = LoopTiming(fileURL: url, timeZone: paris, writer: writer, now: date(12))
        t.record(LoopTimingRecord(date: date(11), loopSeconds: 7))
        writer.flush()
        let again = LoopTiming(fileURL: url, timeZone: paris, writer: writer, now: date(12))
        XCTAssertEqual(again.summary(days: 7, now: date(12)).max, 7)
    }
}
