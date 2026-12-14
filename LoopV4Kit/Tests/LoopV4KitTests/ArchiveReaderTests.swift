import XCTest
@testable import LoopV4Kit

final class ArchiveReaderTests: XCTestCase {
    private var directory: URL!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("archives-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    private func interval(_ day: Int) -> DateInterval { DateInterval(start: date(day), end: date(day + 1)) }

    private func decision(_ counter: Int, day: Int = 5) -> Data {
        Data(#"{"date":"2026-12-\#(String(format: "%02d", day))T10:00:00Z","modificationCounter":\#(counter),"data":{}}"#.utf8)
    }

    private func array(_ items: [Data]) -> Data {
        Data("[".utf8) + Data(items.map { String(decoding: $0, as: UTF8.self) }.joined(separator: ",").utf8) + Data("]".utf8)
    }

    @discardableResult
    private func archive(_ items: [Data], day: Int, kind: ArchiveKind = .dosingDecisions) -> Int? {
        ArchiveWriter.write(json: array(items), day: interval(day), kind: kind, directory: directory, calendar: calendar)
    }

    private func counters(_ items: [Data]) throws -> [Int] {
        try items.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])["modificationCounter"] as? Int ?? -1 }
    }

    func testReaderMergesArchiveAndLiveWithoutDuplicates() throws {
        XCTAssertEqual(archive([decision(1), decision(2)], day: 5), 2)
        let reader = ArchiveReader(directory: directory, calendar: calendar)
        let merged = reader.decisions(from: date(5), to: date(7), live: [decision(2), decision(3, day: 7)])
        XCTAssertEqual(try counters(merged).sorted(), [1, 2, 3])
        // Même compteur, autre date : deux décisions différentes.
        let other = reader.decisions(from: date(5), to: date(7), live: [decision(2, day: 6)])
        XCTAssertEqual(other.count, 3)
        let none = ArchiveReader(directory: directory.appendingPathComponent("absent"), calendar: calendar)
        XCTAssertEqual(try counters(none.decisions(from: date(5), to: date(7), live: [decision(9)])), [9])
    }

    func testReaderReadsOnlyRequestedDays() throws {
        archive([decision(1, day: 4)], day: 4)
        archive([decision(2)], day: 5)
        archive([decision(3, day: 6)], day: 6)
        // Le jour 4 est corrompu : le lire ferait échouer ou changer le résultat.
        let folder = directory.appendingPathComponent("dosing-decisions")
        try Data("pas de la LZFSE".utf8).write(to: folder.appendingPathComponent("2026-12-04.json.lzfse"))
        let reader = ArchiveReader(directory: directory, calendar: calendar)
        XCTAssertEqual(try counters(reader.decisions(from: date(5, 9), to: date(5, 18), live: [])), [2])
        XCTAssertEqual(try counters(reader.decisions(from: date(5), to: date(6, 12), live: [])).sorted(), [2, 3])
    }

    func testDeviceLogDedupByTimestampAndMessage() {
        let a = Data(#"{"type":"send","timestamp":"2026-12-05T10:00:00Z","message":"a"}"#.utf8)
        let b = Data(#"{"type":"send","timestamp":"2026-12-05T10:00:01Z","message":"b"}"#.utf8)
        archive([a, b], day: 5, kind: .deviceLog)
        let reader = ArchiveReader(directory: directory, calendar: calendar)
        XCTAssertEqual(reader.deviceLog(from: date(5), to: date(6), live: [a]).count, 2)
        XCTAssertTrue(reader.decisions(from: date(5), to: date(6), live: []).isEmpty)
    }

    func testWriteLeavesNoTemporaryFileAndCountsEntries() throws {
        XCTAssertEqual(archive([decision(1), decision(2), decision(3)], day: 5), 3)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("dosing-decisions").path)
        XCTAssertEqual(files, ["2026-12-05.json.lzfse"])
        XCTAssertEqual(archive([], day: 6), 0)
    }

    func testCountMismatchWritesNothing() throws {
        let result = ArchiveWriter.write(json: array([decision(1), decision(2)]), day: interval(5), kind: .dosingDecisions,
                                         directory: directory, calendar: calendar,
                                         readBack: { _ in [Data()] })
        XCTAssertNil(result)
        let folder = directory.appendingPathComponent("dosing-decisions")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertTrue(files.isEmpty)
    }

    func testInvalidExportWritesNothing() {
        XCTAssertNil(ArchiveWriter.write(json: Data("pas du json".utf8), day: interval(5), kind: .deviceLog,
                                         directory: directory, calendar: calendar))
    }

    // Point 56 : une journée sans entrée n'écrit aucun fichier d'archive.
    func testEmptyDayWritesNoArchiveFileButIsRecordedAsDone() throws {
        XCTAssertEqual(archive([], day: 8), 0)
        let folder = directory.appendingPathComponent("dosing-decisions")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(files, [ArchiveEmptyDays.fileName])
        XCTAssertEqual(ArchiveEmptyDays.read(in: folder), ["2026-12-08"])
        // Le plan voit le jour comme fait (la purge de la base vivante n'est pas bloquée).
        let seen = ArchivePlan.archivedDays(files: ArchiveEmptyDays.syntheticFileNames(in: folder))
        XCTAssertEqual(seen, ["2026-12-08"])
        // La lecture d'un jour sans fichier rend une liste vide, et les anciens fichiers vides restent lisibles.
        let reader = ArchiveReader(directory: directory, calendar: calendar)
        XCTAssertEqual(reader.decisions(from: date(8), to: date(9), live: []).count, 0)
        try ArchiveCodec.compress(Data("[]".utf8))!.write(to: folder.appendingPathComponent("2026-12-09.json.lzfse"))
        XCTAssertEqual(reader.decisions(from: date(9), to: date(10), live: []).count, 0)
    }

    func testEmptyDaysFileToleratesGarbageAndMissingNewline() throws {
        let folder = directory.appendingPathComponent("device-log")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("2026-12-01\nn'importe quoi\n2026-12-02".utf8).write(to: folder.appendingPathComponent(ArchiveEmptyDays.fileName))
        XCTAssertTrue(ArchiveEmptyDays.add("2026-12-03", in: folder))
        XCTAssertEqual(ArchiveEmptyDays.read(in: folder), ["2026-12-01", "2026-12-02", "2026-12-03"])
        XCTAssertFalse(ArchiveEmptyDays.add("pas une date", in: folder))
        XCTAssertEqual(ArchiveEmptyDays.read(in: directory.appendingPathComponent("absent")), [])
    }
}
