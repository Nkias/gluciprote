import CryptoKit
import Observation
import XCTest
@testable import GlucoprotKit

/// V103, optimisations : chaque raccourci rend exactement le même résultat que le calcul complet.
final class PerformanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func meal(hoursAgo: Double, carbs: Double = 40, bolus: Double = 4) -> Meal {
        Meal(date: now.addingTimeInterval(-hoursAgo * 3600),
             items: [MealItem(foodName: "Test", quantity: 1, unit: "g", grams: 100, carbs: carbs, protein: 0, salt: 0,
                              kcal: 0, fat: 0, satFat: nil, fiber: nil, tracking: nil, portions: 1, potassiumRich: false)],
             glucose: nil, bolus: bolus)
    }

    private func sensor(minutesAgo: Double, mgdl: Double = 120) -> GlucoseReading {
        GlucoseReading(date: now.addingTimeInterval(-minutesAgo * 60), mgdl: mgdl, source: .libre)
    }

    // MARK: Aliments par défaut

    /// Empreinte de la liste telle que le code la construisait avant la ressource JSON.
    func testDefaultFoodsResourceMatchesFormerCode() {
        func text(_ value: Double?) -> String { value.map { "\($0)" } ?? "-" }
        let canon = DefaultFoods.all.map { f in
            [f.name, f.category.rawValue, text(f.carbs), text(f.protein), text(f.salt), text(f.kcal), f.unit ?? "-",
             text(f.unitGrams), text(f.servingGrams), f.tracking?.rawValue ?? "-", "\(f.potassiumRich)",
             f.barcode ?? "-", text(f.fat), text(f.satFat), text(f.fiber), text(f.alcohol)].joined(separator: "|") + "\n"
        }.joined()
        let hash = SHA256.hash(data: Data(canon.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(DefaultFoods.all.count, 219)
        XCTAssertEqual(hash, "6890e19004a3f28250db898452a899079c40d4e019e4163517bf32be0dfd85f7")
    }

    func testMissingDefaultFoodsResourceGivesAnEmptyList() {
        XCTAssertTrue(DefaultFoods.load(nil).isEmpty)
        XCTAssertTrue(DefaultFoods.load(URL(fileURLWithPath: "/absent/default-foods.json")).isEmpty)
    }

    // MARK: Insuline et glucides actifs

    func testOldMealsAreSkippedWithoutChangingAnyValue() {
        var settings = Settings()
        settings.setInsulinDuration(hours: 6, at: now.addingTimeInterval(-40 * 3600))
        settings.setInsulinDuration(hours: 4, at: now.addingTimeInterval(-5 * 3600))
        let meals = (0..<400).map { meal(hoursAgo: Double($0) * 0.25, carbs: Double($0 % 7) * 9, bolus: Double($0 % 5) * 1.3) }
        for offset in stride(from: -48.0, through: 8, by: 0.5) {
            let date = now.addingTimeInterval(offset * 3600), end = date.addingTimeInterval(900)
            let past = meals.filter { $0.date <= date }
            let onBoard = past.reduce(0.0) {
                $0 + $1.bolus * GlucoseModel.insulinRemaining(date.timeIntervalSince($1.date) / 60,
                                                             curve: settings.insulinCurve(at: $1.date))
            }
            XCTAssertEqual(GlucoseModel.insulinOnBoard(meals: meals, at: date, settings: settings), onBoard)
            let covered = past.reduce(0.0) {
                $0 + $1.carbs * (1 - GlucoseModel.carbsAbsorbed(date.timeIntervalSince($1.date) / 60)) / settings.carbRatio(at: $1.date)
            }
            XCTAssertEqual(GlucoseModel.carbsOnBoardInsulin(meals: meals, at: date, settings: settings), covered)
            var effect = 0.0, insulinOnly = 0.0
            for meal in meals {
                let m0 = date.timeIntervalSince(meal.date) / 60, m1 = end.timeIntervalSince(meal.date) / 60
                let carbs = meal.carbs * (GlucoseModel.carbsAbsorbed(m1) - GlucoseModel.carbsAbsorbed(m0))
                let curve = settings.insulinCurve(at: meal.date)
                let insulin = meal.bolus * (GlucoseModel.insulinRemaining(m0, curve: curve) - GlucoseModel.insulinRemaining(m1, curve: curve))
                effect += carbs / settings.carbRatio(at: meal.date) * settings.sensitivity - insulin * settings.sensitivity
                insulinOnly += insulin
            }
            XCTAssertEqual(GlucoseModel.effect(of: meals, from: date, to: end, settings: settings), effect,
                           accuracy: 1e-9)   // même somme dans un autre ordre : seul l'arrondi flottant diffère
            XCTAssertEqual(GlucoseModel.insulinEffect(of: meals, from: date, to: end, settings: settings),
                           -insulinOnly * settings.sensitivity)
        }
    }

    func testSingleCarbRatioShortcut() {
        var settings = Settings()
        XCTAssertEqual(settings.carbRatio(at: now), settings.carbRatioSegment(at: now).grams)
        settings.carbRatioSegments = [CarbRatioSegment(startMinutes: 18 * 60, grams: 6)]
        for hour in 0..<24 {
            let date = now.addingTimeInterval(Double(hour) * 3600)
            XCTAssertEqual(settings.carbRatio(at: date), settings.carbRatioSegment(at: date).grams)
        }
    }

    // MARK: Glycémies

    func testSensorReadingsMergeMatchesFullScan() {
        let existing = stride(from: 3000.0, through: 10, by: -15).map { sensor(minutesAgo: $0) }
            + [GlucoseReading(date: now, mgdl: 90, source: .manual)]
        let incoming = [sensor(minutesAgo: 40), sensor(minutesAgo: 41), sensor(minutesAgo: 0), sensor(minutesAgo: 5),
                        sensor(minutesAgo: 4000)]
        let known = Set(existing.filter { $0.source.isSensor }.map { Int($0.date.timeIntervalSince1970 / 60) })
        for list in [existing, Array(existing.reversed())] {
            let new = Store.unknownSensorReadings(incoming, in: list)
            XCTAssertEqual(new, incoming.filter { !known.contains(Int($0.date.timeIntervalSince1970 / 60)) })
            XCTAssertEqual(Store.inserting(new, into: list).map(\.date), (list + new).map(\.date).sorted())
        }
        let appended = [sensor(minutesAgo: -5), sensor(minutesAgo: -1)]
        XCTAssertEqual(Store.inserting(appended, into: existing), existing + appended.reversed())
    }

    // MARK: Fusion

    func testIndexedMergeKeepsTheSameMeals() {
        let mine = (0..<60).map { meal(hoursAgo: Double($0) * 0.05, carbs: Double($0 % 3) * 20) }
        let theirs = (0..<60).map { meal(hoursAgo: Double($0) * 0.07, carbs: Double($0 % 4) * 20) } + Array(mine.prefix(3))
        let expected = theirs.filter { meal in
            !mine.contains {
                $0.id == meal.id || (abs($0.date.timeIntervalSince(meal.date)) < 5 * 60 && abs($0.carbs - meal.carbs) < 0.5)
            }
        }
        func snapshot(_ meals: [Meal]) -> Store.Snapshot {
            .init(foods: [], meals: meals, settings: Settings(), templates: [], glucoseReadings: [], basalOverrides: [],
                  lipidResults: [])
        }
        let merged = Store.Snapshot.merged(snapshot(mine), snapshot(theirs))
        XCTAssertEqual(Set(merged.meals.map(\.id)), Set((mine + expected).map(\.id)))
        XCTAssertEqual(merged.meals.count, mine.count + expected.count)
    }

    func testUnchangedReloadDoesNotNotify() {
        let store = Store()
        store.apply(store.snapshot)
        final class Flag: @unchecked Sendable { var raised = false }
        let changed = Flag()
        withObservationTracking {
            _ = store.meals
            _ = store.glucoseReadings
            _ = store.settings
        } onChange: { changed.raised = true }
        store.apply(store.snapshot)
        XCTAssertFalse(changed.raised)
    }

    func testInsulinMealsCacheFollowsMealsAndLoopDoses() {
        AlcoholReminder.isSilencedForTests = true
        defer { AlcoholReminder.isSilencedForTests = false }
        let store = Store()
        let added = meal(hoursAgo: 1)
        let before = store.insulinMeals.count
        store.meals.append(added)
        XCTAssertEqual(store.insulinMeals.count, before + 1)
        XCTAssertEqual(store.insulinMeals.last?.id, added.id)
        store.meals.removeAll { $0.id == added.id }
        XCTAssertEqual(store.insulinMeals.count, before)
        // La clé des liens est celle que `LoopMealLog` écrit.
        let previous = LoopMealLog.links
        defer { LoopMealLog.links = previous }
        let defaults = UserDefaults(suiteName: Store.appGroup)
        defaults?.removeObject(forKey: StorageKeys.loopCarbLinks)
        LoopMealLog.links = LoopMealLog.Links()
        XCTAssertNotNil(defaults?.data(forKey: StorageKeys.loopCarbLinks))
    }

    // MARK: Journal des prévisions

    func testForecastWithoutAlertsKeepsTheCurve() throws {
        let readings = stride(from: 90.0, through: 0, by: -5).map { sensor(minutesAgo: $0, mgdl: 80 - (90 - $0) / 5) }
        let meals = [meal(hoursAgo: 1)]
        let full = try XCTUnwrap(GlucoseForecast.make(readings: readings, meals: meals, settings: Settings(), now: now))
        let bare = try XCTUnwrap(GlucoseForecast.make(readings: readings, meals: meals, settings: Settings(), now: now,
                                                      withAlerts: false))
        XCTAssertEqual(bare.points.map(\.value), full.points.map(\.value))
        XCTAssertEqual(bare.trend, full.trend)
        XCTAssertTrue(bare.alerts.isEmpty)
    }

    func testForecastEntryIsComputedOnlyWhenDue() {
        func entry(_ kind: ForecastEntry.Kind) -> ForecastEntry {
            ForecastEntry(kind: kind, createdAt: now, updatedAt: now, modelVersion: 1, sourceID: UUID(), inputs: .init(),
                          predicted: [.init(minutes: 60, value: 100)])
        }
        XCTAssertFalse(ForecastJournal.isDue(entry(.glucose), now: now.addingTimeInterval(64 * 60)))
        XCTAssertTrue(ForecastJournal.isDue(entry(.glucose), now: now.addingTimeInterval(65 * 60)))
        XCTAssertFalse(ForecastJournal.isDue(entry(.bolus), now: now.addingTimeInterval(244 * 60)))
        XCTAssertTrue(ForecastJournal.isDue(entry(.bolus), now: now.addingTimeInterval(245 * 60)))
    }

    // MARK: Fichier illisible

    func testUnreadableFileIsKeptAsideWithoutErasing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("glucoprot.json")
        try Data("un".utf8).write(to: file)
        XCTAssertTrue(UnreadableFile.preserve(file))
        try Data("deux".utf8).write(to: file)
        XCTAssertTrue(UnreadableFile.preserve(file))
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("backup.json") }
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("glucoprot.backup.json")), Data("un".utf8))
    }
}
