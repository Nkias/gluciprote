import XCTest
@testable import LoopV4Kit

final class ProposalLogDailyTests: XCTestCase {
    private var dir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("proposal-daily-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var legacyURL: URL { dir.appendingPathComponent("temp-basal-proposals.json") }
    private func proposal(_ rate: Double, at date: Date) -> TempBasalProposal {
        TempBasalProposal(date: date, rate: rate, scheduled: 0.9, glucose: 85, trend: "stable")
    }
    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("temp-basal-proposals").path)) ?? []).sorted()
    }

    func testEventsGoToOneFilePerDay() {
        let log = ProposalLog(fileURL: legacyURL)
        for d in 0..<3 {
            let date = t0.addingTimeInterval(Double(d) * 86400)
            log.append(.init(date: date, kind: .proposed, proposal: proposal(0.4, at: date)))
        }
        XCTAssertEqual(log.events.count, 3)
        XCTAssertEqual(files().count, 3)
        XCTAssertEqual(log.events(since: t0.addingTimeInterval(86400)).count, 2)
        XCTAssertEqual(ProposalLog(fileURL: legacyURL).events.count, 3)
    }

    func testOldProposalIsStillKnownAfterManyDays() {
        let log = ProposalLog(fileURL: legacyURL)
        let old = proposal(0.4, at: t0)
        log.append(.init(date: t0, kind: .proposed, proposal: old))
        log.append(.init(date: t0.addingTimeInterval(60), kind: .refused, proposal: old))
        for d in 1...5 {
            let date = t0.addingTimeInterval(Double(d) * 86400)
            log.append(.init(date: date, kind: .proposed, proposal: proposal(0.2, at: date)))
        }
        let reopened = ProposalLog(fileURL: legacyURL)
        XCTAssertTrue(reopened.isAnswered(old.id), "refusée il y a 5 jours : jamais applicable")
        XCTAssertEqual(reopened.proposal(id: old.id), old)
    }

    func testOldFileMigratesAndIsKept() throws {
        let events = (0..<50).map { i -> ProposalEvent in
            let d = t0.addingTimeInterval(Double(i) * 7_000)
            return .init(date: d, kind: i % 3 == 0 ? .proposed : .applied, proposal: proposal(0.3 + Double(i % 4) / 10, at: d))
        }
        let original = try JSONEncoder().encode(events)
        try original.write(to: legacyURL)
        let broken = ProposalLog(fileURL: legacyURL)
        broken.dropLineInMigrationForTests = true
        XCTAssertTrue(broken.events.isEmpty)
        XCTAssertEqual(try Data(contentsOf: legacyURL), original)
        XCTAssertTrue(files().isEmpty)
        let log = ProposalLog(fileURL: legacyURL)
        XCTAssertEqual(log.events.map(\.date), events.map(\.date))
        XCTAssertEqual(Set(log.events.map(\.proposal.id)), Set(events.map(\.proposal.id)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertEqual(try Data(contentsOf: legacyURL.appendingPathExtension("ancien")), original)
    }
}
