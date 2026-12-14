import XCTest
@testable import LoopV4Kit

/// Durées de conservation de LoopV4Kit : 365 jours (v98, tâche 8). Le rejeu et la reconstitution restent sur 14 jours.
final class RetentionTests: XCTestCase {
    func testEveryJournalKeepsOneYear() {
        XCTAssertEqual(GhostInputStore.retentionDays, 365)
        XCTAssertEqual(GhostArchive.detailDays, 365)
        XCTAssertEqual(GhostArchive.summaryDays, 400, "inchangé")
        XCTAssertEqual(GhostJournal.retentionDays, 365.0)
        XCTAssertEqual(ProposalLog.retentionDays, 365.0)
        XCTAssertEqual(ProposalLog.maxEvents, 20_000)
        XCTAssertEqual(MealDetectorObserver.retentionDays, 365.0)
        XCTAssertEqual(AnnouncedMealJournal.retention, 365 * 86400)
        XCTAssertEqual(PilotLog.keptDays, 365.0)
        XCTAssertEqual(DebriefStore.retentionDays, 365.0)
        XCTAssertEqual(DebriefStore.maxRecords, 1_200)
        XCTAssertEqual(BasalCutStore.retentionDays, 365.0)
        XCTAssertEqual(BasalCutStore.maxCuts, 3_000)
    }

    private func input(_ date: Date) -> GhostInput {
        let paris = TimeZone(identifier: "Europe/Paris")!
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: date.addingTimeInterval(-$0 * 60), mgdl: 150) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: date.addingTimeInterval($0 * 60), mgdl: 150) }
        return GhostInput(date: date, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    func testInputStoreKeepsDay300() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("retention-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = GhostInputStore(directory: dir)
        let today = Date(timeIntervalSinceReferenceDate: 818_294_400)
        for back in [366, 300, 1] { store.append(input(today.addingTimeInterval(-Double(back) * 86400))) }
        store.append(input(today))
        JournalWriter.shared.flush()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") || $0.hasSuffix(".jsonl.lzfse") }
        let tz = TimeZone.current
        XCTAssertTrue(names.contains("ghost-inputs-" + GhostInputStore.dayName(today.addingTimeInterval(-300 * 86400), timeZone: tz) + ".jsonl.lzfse"),
                      "J − 300 gardé : \(names)")
        XCTAssertFalse(names.contains("ghost-inputs-" + GhostInputStore.dayName(today.addingTimeInterval(-366 * 86400), timeZone: tz) + ".jsonl.lzfse"),
                       "J − 366 supprimé : \(names)")
    }

    func testReplayLoadsOnlyFourteenDays() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("retention-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = GhostJournal(fileURL: dir.appendingPathComponent("ghost-journal.json"))
        let today = Date(timeIntervalSinceReferenceDate: 818_294_400)
        for back in [300, 100, 20, 13, 5, 0] {
            let date = today.addingTimeInterval(-Double(back) * 86400)
            GhostEngine.run(input(date), journal: journal)
        }
        let replay = journal.replayInputs().inputs
        XCTAssertEqual(replay.count, 3, "13, 5 et 0 jours seulement")
        XCTAssertEqual(journal.inputStore?.load().inputs.count, 6, "les fichiers, eux, sont tous gardés")
    }
}
