import XCTest
@testable import LoopV4Kit

/// Entrées des boucles compressées après 2 jours (v98, tâche 11).
final class GhostInputStoreCompressionTests: XCTestCase {
    private let today = Date(timeIntervalSinceReferenceDate: 818_294_400)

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

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ghost-lzfse-\(UUID().uuidString)")
    }

    private func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func day(_ back: Int) -> String {
        GhostInputStore.dayName(today.addingTimeInterval(-Double(back) * 86400), timeZone: TimeZone(identifier: "Europe/Paris")!)
    }

    func testOldDayIsCompressedAndStillLoads() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = GhostInputStore(directory: dir)
        for back in [5, 3, 1] { store.append(input(today.addingTimeInterval(-Double(back) * 86400))) }
        let before = store.load().inputs
        store.append(input(today))
        JournalWriter.shared.flush()
        let files = names(dir)
        XCTAssertTrue(files.contains("ghost-inputs-\(day(5)).jsonl.lzfse"), "\(files)")
        XCTAssertTrue(files.contains("ghost-inputs-\(day(3)).jsonl.lzfse"), "\(files)")
        XCTAssertFalse(files.contains("ghost-inputs-\(day(5)).jsonl"), "original supprimé")
        XCTAssertTrue(files.contains("ghost-inputs-\(day(1)).jsonl"), "J − 1 pas compressé")
        let after = store.load().inputs
        XCTAssertEqual(after.count, before.count + 1)
        XCTAssertEqual(Array(after.prefix(before.count)).map(\.date), before.map(\.date))
        XCTAssertEqual(after.first?.glucose, before.first?.glucose)
    }

    func testCompressionFailureKeepsOriginal() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = GhostInputStore(directory: dir)
        store.append(input(today.addingTimeInterval(-5 * 86400)))
        let name = "ghost-inputs-\(day(5)).jsonl"
        // La cible de la copie est un dossier : l'écriture échoue.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(name + ".lzfse"), withIntermediateDirectories: false)
        store.append(input(today))
        JournalWriter.shared.flush()
        XCTAssertTrue(names(dir).contains(name), "original gardé")
        XCTAssertEqual(store.load().inputs.count, 2)
    }

    func testCompressionNotOnLoopPath() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = GhostInputStore(directory: dir)
        store.append(input(today.addingTimeInterval(-5 * 86400)))
        // File des journaux bloquée : append doit rendre la main quand même, sans avoir compressé.
        let gate = DispatchSemaphore(value: 0)
        JournalWriter.shared.perform { gate.wait() }
        store.append(input(today))
        XCTAssertTrue(names(dir).contains("ghost-inputs-\(day(5)).jsonl"), "pas encore compressé")
        gate.signal()
        JournalWriter.shared.flush()
        XCTAssertTrue(names(dir).contains("ghost-inputs-\(day(5)).jsonl.lzfse"))
    }
}
