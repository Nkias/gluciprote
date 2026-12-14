import XCTest
@testable import LoopV4Kit

final class PumpHistoryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pump-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fixtureText() throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "pump-history-v1", withExtension: "jsonl", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func write(_ text: String, as name: String) throws {
        try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func testFixtureDecodes() throws {
        try write(try fixtureText(), as: "patch-1234.jsonl")
        let records = PumpHistoryReader(directory: directory).records(since: .distantPast)
        XCTAssertEqual(records.count, 3)

        let bolus = records[0]
        XCTAssertEqual(bolus.format, 1)
        XCTAssertEqual(bolus.patchId, 1234)
        XCTAssertEqual(bolus.sequence, 57)
        XCTAssertEqual(bolus.type, 1)
        XCTAssertEqual(bolus.readAt, Date(timeIntervalSince1970: 1765000000))
        XCTAssertEqual(bolus.clockOffset, -12)
        XCTAssertEqual(bolus.raw, "aa0001")
        XCTAssertEqual(bolus.bolus, PumpBolus(start: Date(timeIntervalSince1970: 1764999000), bolusType: 1, wizard: false,
                                              cause: 0, programmed: 4, delivered: 2.5, extendedProgrammed: 0,
                                              extendedMinutes: 0, extendedDelivered: 0))
        XCTAssertNil(bolus.basal)
        XCTAssertNil(bolus.dailyTotal)

        let basal = try XCTUnwrap(records[1].basal)
        XCTAssertEqual(basal.start, Date(timeIntervalSince1970: 1764990000))
        XCTAssertEqual(basal.end, Date(timeIntervalSince1970: 1764993600))
        XCTAssertEqual(basal.type, 6)
        XCTAssertEqual(basal.endReason, 7)
        XCTAssertEqual(basal.rate, 0.3)
        XCTAssertEqual(basal.delivered, 0.3)
        XCTAssertEqual(basal.percent, 50)
        XCTAssertTrue(basal.isTemp)
        XCTAssertTrue(basal.endedByPumpStop)

        let total = try XCTUnwrap(records[2].dailyTotal)
        XCTAssertNil(records[2].clockOffset)
        XCTAssertEqual(total, PumpDailyTotal(date: Date(timeIntervalSince1970: 1764979200), timeZoneOffset: 3600,
                                             minutes: 1440, total: 32.5, basal: 18.25))
    }

    func testBadLineSkipped() throws {
        let lines = try fixtureText().split(separator: "\n").map(String.init)
        try write([lines[0], "{pas du json", "", lines[1]].joined(separator: "\n"), as: "patch-1234.jsonl")
        let records = PumpHistoryReader(directory: directory).records(since: .distantPast)
        XCTAssertEqual(records.map(\.sequence), [57, 58])
    }

    func testRecordsSortedAcrossPatches() throws {
        let lines = try fixtureText().split(separator: "\n").map(String.init)
        // Patch 1300 écrit avant le patch 1234, séquences en désordre.
        let other = lines[0].replacingOccurrences(of: "\"patchId\":1234", with: "\"patchId\":1300")
            .replacingOccurrences(of: "\"sequence\":57", with: "\"sequence\":3")
        try write(other, as: "a.jsonl")
        try write([lines[2], lines[0], lines[1]].joined(separator: "\n"), as: "z.jsonl")
        let reader = PumpHistoryReader(directory: directory)
        let all = reader.records(since: .distantPast)
        XCTAssertEqual(all.map { "\($0.patchId)-\($0.sequence)" }, ["1234-57", "1234-58", "1234-59", "1300-3"])
        XCTAssertEqual(reader.records(patchId: 1300).map(\.sequence), [3])
        XCTAssertEqual(reader.records(patchId: 1234).count, 3)
        // since : sur readAt.
        XCTAssertEqual(reader.records(since: Date(timeIntervalSince1970: 1765000150)).map(\.sequence), [59])
    }

    func testEndedByPumpStop() {
        func segment(_ reason: Int) -> PumpBasalSegment {
            PumpBasalSegment(start: Date(), end: Date(), type: 1, endReason: reason, rate: 1, delivered: 1, percent: 100)
        }
        XCTAssertTrue(segment(7).endedByPumpStop)
        XCTAssertTrue(segment(1).endedByPumpStop)
        XCTAssertTrue(segment(20).endedByPumpStop)
        XCTAssertFalse(segment(18 + 3).endedByPumpStop)
        XCTAssertFalse(segment(0).endedByPumpStop)
    }

    /// Point 25 : un enregistrement ancien lu tard est écarté de la fenêtre de comparaison (sa dose n'y serait plus).
    func testEventsSinceUsesEventDateNotReadDate() throws {
        try write(try fixtureText(), as: "patch-1234.jsonl")
        let reader = PumpHistoryReader(directory: directory)
        // Fixture : bolus du 1764999000 lu à 1765000000, basale finie à 1764993600 lue plus tard.
        let all = reader.records(since: .distantPast)
        let lateRead = Date(timeIntervalSince1970: 1_764_998_900)
        XCTAssertEqual(reader.records(eventsSince: lateRead).count, all.count - all.filter {
            ($0.bolus?.start ?? $0.basal?.end ?? $0.readAt) < lateRead }.count)
        XCTAssertFalse(reader.records(eventsSince: lateRead).contains { $0.basal != nil })
        XCTAssertTrue(reader.records(eventsSince: lateRead).contains { $0.bolus != nil })
    }
}
