import XCTest
@testable import LoopV4Kit

final class PumpCheckViewsTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Paris")!
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pump-check-views-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func journal(read: Date?, patches: Set<Int> = []) -> PumpCheckJournal {
        let journal = PumpCheckJournal(fileURL: directory.appendingPathComponent("pump-check.json"))
        if let read {
            journal.noteRead(PumpCheckResult(discrepancies: [], concordant: [], matchedPatches: patches, clockOffset: nil,
                                             clockSkewed: false), now: read)
        }
        return journal
    }

    private func entry(_ id: String, status: PumpCheckEntry.Status, appliedAt: Date? = nil) -> PumpCheckEntry {
        let d = PumpCheckDiscrepancy(id: id, kind: .bolus, direction: .more, start: date(8, 12), loopUnits: 1, pumpUnits: 2,
                                     patchId: 12, sequence: 1)
        return PumpCheckEntry(discrepancy: d, detectedAt: date(8, 12), action: .observeOnly, status: status,
                              noticeText: "x", deliverAt: date(8, 12), appliedAt: appliedAt)
    }

    func testSummaryDuringObservation() {
        let j = journal(read: date(6, 9))
        let s = PumpCheckSettingsSection.summary(journal: j, now: date(8, 14, 5), timeZone: tz, currentPatch: 12, journalSize: 2_048)
        XCTAssertEqual(s.stateLine, "Observation jusqu'au 13 décembre")
        XCTAssertEqual(s.lastReadLine, "Dernière lecture réussie : le 6 décembre à 9 h")
        XCTAssertEqual(s.sizeLine, "Taille des journaux : 2 Ko")
    }

    func testSummaryActive() {
        let j = journal(read: date(1, 9), patches: [12])
        let s = PumpCheckSettingsSection.summary(journal: j, now: date(9, 14, 5), timeZone: tz, currentPatch: 12, journalSize: 0)
        XCTAssertEqual(s.stateLine, "Correction active")
        XCTAssertEqual(s.lastReadLine, "Dernière lecture réussie : le 1 décembre à 9 h")
    }

    func testSummaryWaitingForMatch() {
        let j = journal(read: date(9, 14, 5), patches: [11])
        let s = PumpCheckSettingsSection.summary(journal: j, now: date(20, 9), timeZone: tz, currentPatch: 12, journalSize: 1_500_000)
        XCTAssertEqual(s.stateLine, "Correction en attente : aucune concordance encore sur ce patch")
        XCTAssertEqual(s.sizeLine, "Taille des journaux : 1,5 Mo")
    }

    func testLastReadToday() {
        let j = journal(read: date(8, 14, 5))
        let s = PumpCheckSettingsSection.summary(journal: j, now: date(8, 15), timeZone: tz, currentPatch: nil, journalSize: 0)
        XCTAssertEqual(s.lastReadLine, "Dernière lecture réussie : aujourd'hui 14 h 05")
        let empty = PumpCheckJournal(fileURL: directory.appendingPathComponent("vide.json"))
        let none = PumpCheckSettingsSection.summary(journal: empty, now: date(8, 15), timeZone: tz,
                                                    currentPatch: nil, journalSize: 0)
        XCTAssertEqual(none.lastReadLine, "Aucune lecture réussie")
    }

    func testTimingAndSharedLines() {
        let j = journal(read: date(8, 9))
        let s = PumpCheckSettingsSection.summary(journal: j, now: date(8, 15), timeZone: tz, currentPatch: nil, journalSize: 0,
                                                 loopSeconds: (median: 1.3, max: 8), sharedLine: "Réglages partagés : 12 Ko")
        XCTAssertEqual(s.timingLine, "Durée des boucles : médiane 1,3 s, maximum 8 s (7 jours)")
        XCTAssertEqual(s.sharedLine, "Réglages partagés : 12 Ko")
        let none = PumpCheckSettingsSection.summary(journal: j, now: date(8, 15), timeZone: tz, currentPatch: nil, journalSize: 0)
        XCTAssertEqual(none.timingLine, "Durée des boucles : aucune mesure")
    }

    func testCountLine() {
        let j = journal(read: date(8, 9))
        XCTAssertEqual(PumpCheckSettingsSection.summary(journal: j, now: date(8, 15), timeZone: tz, currentPatch: nil, journalSize: 0).countLine,
                       "Écarts trouvés : 0")
        j.add([entry("a", status: .corrected), entry("b", status: .confirmed, appliedAt: date(8, 13)),
               entry("c", status: .observed)])
        XCTAssertEqual(PumpCheckSettingsSection.summary(journal: j, now: date(8, 15), timeZone: tz, currentPatch: nil, journalSize: 0).countLine,
                       "Écarts trouvés : 3, dont 2 corrigés")
    }

    func testHistorySwitchDefaultsOnAndWritesInverseKey() {
        let suite = "PumpHistorySwitchTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(PumpHistorySwitch.isReadingEnabled(defaults: defaults), "Activé par défaut.")
        XCTAssertEqual(PumpHistorySwitch.key, "loopv4.pumpHistoryOff")

        PumpHistorySwitch.setReadingEnabled(false, defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: "loopv4.pumpHistoryOff"), "true = lecture coupée.")
        XCTAssertFalse(PumpHistorySwitch.isReadingEnabled(defaults: defaults))

        PumpHistorySwitch.setReadingEnabled(true, defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: "loopv4.pumpHistoryOff"))
        XCTAssertTrue(PumpHistorySwitch.isReadingEnabled(defaults: defaults))
    }
}
