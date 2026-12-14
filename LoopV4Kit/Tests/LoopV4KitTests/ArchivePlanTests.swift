import XCTest
@testable import LoopV4Kit

final class ArchivePlanTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func key(_ date: Date) -> String { ArchivePlan.dayKey(date, calendar: calendar) }

    /// Tous les jours de `from` à `to` inclus (début de jour).
    private func keys(from: Date, to: Date) -> Set<String> {
        var result = Set<String>()
        var day = from
        while day <= to {
            result.insert(key(day))
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return result
    }

    func testArchivesDaysOlderThanFourteen() {
        let now = date(2026, 12, 20, 12)
        let all = ArchivePlan.daysToArchive(archived: [], now: now, calendar: calendar)
        XCTAssertEqual(all.first?.start, date(2025, 12, 20))
        XCTAssertEqual(all.last?.start, date(2026, 12, 5))
        XCTAssertEqual(all.last?.end, date(2026, 12, 6))
        XCTAssertEqual(ArchivePlan.liveDays, 14)
        let partial = ArchivePlan.daysToArchive(archived: keys(from: date(2025, 12, 20), to: date(2026, 12, 3)), now: now,
                                                calendar: calendar)
        XCTAssertEqual(partial.map(\.start), [date(2026, 12, 4), date(2026, 12, 5)])
        XCTAssertTrue(ArchivePlan.daysToArchive(archived: keys(from: date(2025, 12, 20), to: date(2026, 12, 5)), now: now,
                                                calendar: calendar).isEmpty)
    }

    func testNoPurgeWhileADayIsMissing() {
        let now = date(2026, 12, 20, 12)
        var archived = keys(from: date(2025, 12, 20), to: date(2026, 12, 5))
        archived.remove(key(date(2026, 3, 3)))
        XCTAssertNil(ArchivePlan.purgeBefore(archived: archived, now: now, calendar: calendar))
        XCTAssertNil(ArchivePlan.purgeBefore(archived: [], now: now, calendar: calendar))
        // Le dernier jour (J - 15) manque : rien non plus.
        let almost = keys(from: date(2025, 12, 20), to: date(2026, 12, 4))
        XCTAssertNil(ArchivePlan.purgeBefore(archived: almost, now: now, calendar: calendar))
    }

    func testPurgeDateIsMidnightFourteenDaysAgo() {
        let now = date(2026, 12, 20, 12)
        let archived = keys(from: date(2025, 12, 20), to: date(2026, 12, 5))
        XCTAssertEqual(ArchivePlan.purgeBefore(archived: archived, now: now, calendar: calendar), date(2026, 12, 6))
        // Plus de jours archivés que nécessaire : même date.
        XCTAssertEqual(ArchivePlan.purgeBefore(archived: archived.union([key(date(2026, 12, 6))]), now: now, calendar: calendar),
                       date(2026, 12, 6))
    }

    func testDaylightSavingDayIsOneFile() {
        let now = date(2026, 11, 12, 12)
        let days = ArchivePlan.daysToArchive(archived: [], now: now, calendar: calendar)
        let change = days.filter { ArchivePlan.fileName(for: $0, calendar: calendar) == "2026-10-25.json.lzfse" }
        XCTAssertEqual(change.count, 1)
        XCTAssertEqual(change[0].duration, 25 * 3600)
        let spring = ArchivePlan.daysToArchive(archived: [], now: date(2026, 4, 20, 12), calendar: calendar)
            .filter { ArchivePlan.fileName(for: $0, calendar: calendar) == "2026-03-29.json.lzfse" }
        XCTAssertEqual(spring.count, 1)
        XCTAssertEqual(spring[0].duration, 23 * 3600)
        for (a, b) in zip(days, days.dropFirst()) { XCTAssertEqual(a.end, b.start) }
    }

    func testExpiredArchivesAfterOneYear() {
        let now = date(2026, 12, 20, 12)
        let files = ["2025-12-19.json.lzfse", "2025-12-20.json.lzfse", "2026-12-01.json.lzfse", "2024-01-01.json.lzfse.tmp",
                     "notes.txt"]
        XCTAssertEqual(ArchivePlan.expired(files: files, now: now, calendar: calendar), ["2025-12-19.json.lzfse"])
        XCTAssertEqual(ArchivePlan.keptDays, 365)
    }

    func testArchivedDaysIgnoreTemporaryFiles() {
        let days = ArchivePlan.archivedDays(files: ["2026-12-01.json.lzfse", "2026-12-02.json.lzfse.tmp", "x"])
        XCTAssertEqual(days, ["2026-12-01"])
    }

    func testAlertAfterThreeFailures() {
        XCTAssertFalse(ArchivePlan.shouldAlert(consecutiveFailures: 2))
        XCTAssertTrue(ArchivePlan.shouldAlert(consecutiveFailures: 3))
        XCTAssertEqual(ArchivePlan.alertText, "Archivage des journaux en échec depuis 3 jours.")
    }
}
