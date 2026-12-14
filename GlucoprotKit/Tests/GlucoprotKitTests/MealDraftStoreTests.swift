import XCTest
@testable import GlucoprotKit

final class MealDraftStoreTests: XCTestCase {
    private func tempFolder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meal-draft-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func snapshot(at date: Date = Date(timeIntervalSince1970: 1_000_000)) -> MealDraftSnapshot {
        MealDraftSnapshot(savedAt: date, entries: [.init(food: Food(name: "Riz", carbs: 28, protein: 3), quantity: 150, mode: .grams)],
                          moment: .lunch, platePhotos: [Data([1, 2, 3])])
    }

    func test_writtenThenReadBack() throws {
        let url = tempFolder().appendingPathComponent("meal-draft.json")
        XCTAssertTrue(MealDraftStore.write(snapshot(), to: url))
        let read = try XCTUnwrap(MealDraftStore.read(from: url))
        XCTAssertEqual(read.entries.count, 1)
        XCTAssertEqual(read.entries[0].food.name, "Riz")
        XCTAssertEqual(read.entries[0].quantity, 150)
        XCTAssertEqual(read.platePhotos, [Data([1, 2, 3])])
        XCTAssertEqual(read.moment, .lunch)
    }

    func test_corruptedFileIsIgnoredAndLeftInPlace() throws {
        let url = tempFolder().appendingPathComponent("meal-draft.json")
        try Data("{ pas du json".utf8).write(to: url)
        XCTAssertNil(MealDraftStore.read(from: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(MealDraftStore.read(from: url.deletingLastPathComponent().appendingPathComponent("absent.json")))
    }

    func test_missingKeysDecodeWithDefaultsAndBadEntryIsSkipped() throws {
        let url = tempFolder().appendingPathComponent("meal-draft.json")
        let good = try JSONEncoder().encode(snapshot().entries[0])
        let json = "{\"entries\":[\(String(decoding: good, as: UTF8.self)),{\"bad\":1}]}"
        try Data(json.utf8).write(to: url)
        let read = try XCTUnwrap(MealDraftStore.read(from: url))
        XCTAssertEqual(read.entries.count, 1)
        XCTAssertTrue(read.platePhotos.isEmpty)
        XCTAssertNil(read.moment)
    }

    func test_markSavedEmptiesTheDraftWithoutDeletingTheFile() {
        let url = tempFolder().appendingPathComponent("meal-draft.json")
        MealDraftStore.write(snapshot(), to: url)
        MealDraftStore.markSaved(at: url)
        XCTAssertNil(MealDraftStore.read(from: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func test_reminderOnlyForOldDraft() {
        let saved = Date(timeIntervalSince1970: 1_000_000)
        let draft = snapshot(at: saved)
        XCTAssertNil(MealDraftStore.reminder(for: draft, now: saved.addingTimeInterval(MealDraftStore.reminderAfter - 1)))
        let text = MealDraftStore.reminder(for: draft, now: saved.addingTimeInterval(MealDraftStore.reminderAfter))
        XCTAssertTrue(text?.contains("Repas reconnu, pas enregistré") == true)
    }

    func test_everySaveExitIsJournaledWithItsCause() throws {
        let url = tempFolder().appendingPathComponent("meal-steps.jsonl")
        for exit in MealSaveExit.allCases {
            XCTAssertFalse(MealStepJournal.recordExit(exit, to: url).isEmpty)
        }
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, MealSaveExit.allCases.count)
        for (line, exit) in zip(lines, MealSaveExit.allCases) {
            XCTAssertTrue(line.contains("save.exit"))
            XCTAssertTrue(line.contains(exit.rawValue))
        }
    }
}
