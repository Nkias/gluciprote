import UIKit
import XCTest
@testable import GlucoprotKit

/// Photos d'assiette hors de glucoprot.json (V104). Dossiers temporaires, valeurs fictives.
final class PlatePhotoFilesTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("plate-photos", isDirectory: true) }
    private var main: URL { root.appendingPathComponent("glucoprot.json") }
    private var copy: URL { root.appendingPathComponent("glucoprot.avant-photos.json") }
    private let photos = [Data([1, 2, 3]), Data([4, 5])]

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("plate-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func meal() -> Meal {
        Meal(date: Date(timeIntervalSince1970: 1_800_000_000), items: [], glucose: 100, bolus: 2, platePhotos: photos)
    }

    private func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func test_migrationGardeLesOctets() throws {
        let original = meal()
        let moved = PlatePhotoFiles.externalized(original, in: folder)
        XCTAssertNil(moved.platePhotos)
        let names = try XCTUnwrap(moved.photoFiles)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names[0].hasPrefix("\(original.id.uuidString)-0-"))
        XCTAssertTrue(names[1].hasPrefix("\(original.id.uuidString)-1-"))
        XCTAssertEqual(try names.map { try Data(contentsOf: folder.appendingPathComponent($0)) }, photos)
        XCTAssertEqual(moved.bolus, original.bolus)
        XCTAssertEqual(moved.date, original.date)
    }

    func test_migrationRejoueeSansDoublon() {
        let original = meal()
        let first = PlatePhotoFiles.externalized(original, in: folder)
        let second = PlatePhotoFiles.externalized(original, in: folder)
        XCTAssertEqual(first.photoFiles, second.photoFiles)
        XCTAssertEqual(files().count, 2)
    }

    func test_ecritureRateeGardeToutesLesPhotos() {
        let original = meal()
        var writes = 0
        let result = PlatePhotoFiles.externalized(original, in: folder) { data, url in
            writes += 1
            if writes > 1 { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url)
        }
        XCTAssertEqual(result, original)
    }

    func test_relectureDifferenteGardeLesPhotos() {
        let original = meal()
        let result = PlatePhotoFiles.externalized(original, in: folder) { data, url in try data.prefix(1).write(to: url) }
        XCTAssertEqual(result, original)
    }

    func test_copieOrigine() throws {
        XCTAssertFalse(PlatePhotoFiles.preserveOriginal(main))
        let first = Data(repeating: 7, count: 100)
        try first.write(to: main)
        XCTAssertTrue(PlatePhotoFiles.preserveOriginal(main))
        try Data([9]).write(to: main)
        XCTAssertTrue(PlatePhotoFiles.preserveOriginal(main))
        XCTAssertEqual(try Data(contentsOf: copy), first)
    }

    func test_migrationSansCopieOrigine() {
        let meals = [meal()]
        XCTAssertEqual(PlatePhotoFiles.migrated(meals, main: main), meals)
        XCTAssertTrue(files().isEmpty)
    }

    func test_migrationCopieAvantRetrait() throws {
        let original = Data("fichier d'origine".utf8)
        try original.write(to: main)
        let moved = PlatePhotoFiles.migrated([meal()], main: main)
        XCTAssertEqual(try Data(contentsOf: copy), original)
        XCTAssertNil(moved[0].platePhotos)
        XCTAssertEqual(moved[0].photoFiles?.count, 2)
        // Deuxième passage : rien à faire.
        XCTAssertEqual(PlatePhotoFiles.migrated(moved, main: main), moved)
    }

    /// La V103 ignore la clé `photoFiles`, et un repas sans elle se relit.
    func test_compatibiliteV103() throws {
        struct MealV103: Decodable {
            var id: UUID
            var date: Date
            var bolus: Double
            var platePhotos: [Data]?
        }
        let moved = PlatePhotoFiles.externalized(meal(), in: folder)
        let old = try JSONDecoder().decode(MealV103.self, from: JSONEncoder().encode(moved))
        XCTAssertEqual(old.id, moved.id)
        XCTAssertNil(old.platePhotos)
        XCTAssertNil(try JSONDecoder().decode(Meal.self, from: JSONEncoder().encode(meal())).photoFiles)
    }

    /// Un glucoprot.json écrit à la forme de la V103 (photos incluses, sans `photoFiles`) se relit.
    func test_fichierV103SeRelit() throws {
        let json = """
        {"foods":[{"id":"00000000-0000-0000-0000-000000000001","name":"Aliment fictif","category":"autres","carbs":20,
          "protein":5,"salt":0,"potassiumRich":false,"isFavorite":false}],
         "meals":[{"id":"00000000-0000-0000-0000-000000000002","date":800000000,"glucose":100,"bolus":2,"moment":"lunch",
          "items":[{"id":"00000000-0000-0000-0000-000000000003","foodName":"Aliment fictif","quantity":100,"unit":"g","grams":100,
           "carbs":20,"protein":5,"salt":0,"portions":1,"potassiumRich":false}],
          "platePhotos":["AQID"]}],
         "settings":{"carbRatio":10,"targetGlucose":100,"sensitivity":50},
         "glucoseReadings":[{"id":"00000000-0000-0000-0000-000000000004","date":800000000,"mgdl":100,"source":"loop"}]}
        """
        let snapshot = try JSONDecoder().decode(Store.Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.foods.map(\.carbs), [20])
        XCTAssertEqual(snapshot.meals.first?.platePhotos, [Data([1, 2, 3])])
        XCTAssertNil(snapshot.meals.first?.photoFiles)
        XCTAssertEqual(snapshot.meals.first?.bolus, 2)
        XCTAssertEqual(snapshot.settings.carbRatio, 10)
        XCTAssertEqual(snapshot.resolvedReadings.map(\.mgdl), [100])
    }

    func test_photoReduite() {
        func image(_ width: CGFloat, _ height: CGFloat) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        XCTAssertEqual(PlateAnalyzer.resized(image(3136, 2000)).size, CGSize(width: 1568, height: 1000))
        XCTAssertEqual(PlateAnalyzer.resized(image(800, 600)).size, CGSize(width: 800, height: 600))
    }
}
