import XCTest
@testable import GlucoprotKit

final class PlateEvidenceTests: XCTestCase {
    private func item(_ name: String, grams: Double, carbs: Double) -> PlateEstimate.Item {
        PlateEstimate.Item(name: name, dish: nil, matchedFood: nil, grams: grams, carbsPer100g: carbs,
                           proteinPer100g: 0, kcalPer100g: 0, saltPer100g: 0, confidence: "moyenne")
    }

    func test_twoViewsOfOneDishEqualSingleAnalysis() {
        let top = [item("riz", grams: 200, carbs: 28)]
        let top_and_side = [item("riz", grams: 220, carbs: 28)]
        var single = PlateEvidence(); single.apply(top_and_side, kind: .sameDish)
        var twice = PlateEvidence(); twice.apply(top, kind: .sameDish); twice.apply(top_and_side, kind: .sameDish)
        XCTAssertEqual(twice.carbs, single.carbs, accuracy: 0.001)
        XCTAssertEqual(twice.carbs, 61.6, accuracy: 0.001)
        XCTAssertEqual(twice.items.count, 1)
    }

    func test_dishPlusDessertIsSum() {
        var e = PlateEvidence()
        e.apply([item("riz", grams: 200, carbs: 28)], kind: .sameDish)
        e.apply([item("tarte", grams: 100, carbs: 40)], kind: .otherDish)
        XCTAssertEqual(e.carbs, 56 + 40, accuracy: 0.001)
    }

    func test_newViewOfSecondDishReplacesOnlyIt() {
        var e = PlateEvidence()
        e.apply([item("riz", grams: 200, carbs: 28)], kind: .sameDish)
        e.apply([item("tarte", grams: 100, carbs: 40)], kind: .otherDish)
        e.apply([item("tarte", grams: 120, carbs: 40)], kind: .sameDish)
        XCTAssertEqual(e.carbs, 56 + 48, accuracy: 0.001)
    }
}

final class PlateMealBufferTests: XCTestCase {
    private func estimate(_ grams: Double, carbs: Double = 28) -> PlateEstimate {
        PlateEstimate(items: [.init(name: "riz", dish: nil, matchedFood: nil, grams: grams, carbsPer100g: carbs,
                                    proteinPer100g: 0, kcalPer100g: 0, saltPer100g: 0, confidence: "moyenne")], notes: "")
    }

    func test_sameDishReplacesPreviousItemsAndPhotos() {
        var buffer = PlateMealBuffer()
        let first = UUID(), second = UUID()
        XCTAssertTrue(buffer.apply(.otherDish, photos: [Data([1])], estimate: estimate(200), newIDs: [first]).isEmpty)
        let removed = buffer.apply(.sameDish, photos: [Data([1]), Data([2])], estimate: estimate(220), newIDs: [second])
        XCTAssertEqual(removed, [first])
        XCTAssertEqual(buffer.dishes.count, 1)
        XCTAssertEqual(buffer.photos.count, 2)
        XCTAssertEqual(buffer.estimate?.items.count, 1)
    }

    /// Repas repris après une fermeture de l'app : « même plat » remplace encore le bon plat, sans toucher aux ajouts à la main.
    func test_draftKeepsDishesSoSameDishStillReplaces() throws {
        var buffer = PlateMealBuffer()
        let manual = UUID(), rice = UUID(), pie = UUID()
        _ = buffer.apply(.otherDish, photos: [Data([1]), Data([2])], estimate: estimate(200), newIDs: [rice])
        _ = buffer.apply(.otherDish, photos: [Data([3])], estimate: estimate(100), newIDs: [pie])
        let food = Food(name: "Riz", carbs: 28, protein: 3)
        let saved = MealDraftSnapshot(savedAt: .now, entries: (0..<3).map { _ in .init(food: food, quantity: 1, mode: .grams) },
                                      platePhotos: buffer.photos, dishes: buffer.draft(itemIDs: [manual, rice, pie]))
        let read = try JSONDecoder().decode(MealDraftSnapshot.self, from: JSONEncoder().encode(saved))
        let ids = [UUID(), UUID(), UUID()]
        var restored = PlateMealBuffer(draft: read.dishes, photos: read.platePhotos, itemIDs: ids)
        XCTAssertEqual(restored.dishes.map(\.photos.count), [2, 1])
        XCTAssertEqual(restored.apply(.sameDish, photos: [Data([4])], estimate: estimate(90), newIDs: [UUID()]), [ids[2]])
    }

    /// Brouillon d'avant la V103 ou incohérent : aucun plat, donc aucun aliment retiré par erreur.
    func test_unreadableDraftDishesAreIgnored() {
        XCTAssertTrue(PlateMealBuffer(draft: nil, photos: [Data([1])], itemIDs: [UUID()]).isEmpty)
        let far = MealDraftSnapshot.Dish(entryIndexes: [4], photoCount: 1, estimate: estimate(1))
        XCTAssertTrue(PlateMealBuffer(draft: [far], photos: [Data([1])], itemIDs: [UUID()]).isEmpty)
        let photos = MealDraftSnapshot.Dish(entryIndexes: [0], photoCount: 3, estimate: estimate(1))
        XCTAssertTrue(PlateMealBuffer(draft: [photos], photos: [Data([1])], itemIDs: [UUID()]).isEmpty)
    }

    func test_otherDishAddsAndRemovesNothing() {
        var buffer = PlateMealBuffer()
        _ = buffer.apply(.otherDish, photos: [Data([1])], estimate: estimate(200), newIDs: [UUID()])
        let removed = buffer.apply(.otherDish, photos: [Data([2])], estimate: estimate(100), newIDs: [UUID()])
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(buffer.estimate?.items.count, 2)
        XCTAssertEqual(buffer.photos.count, 2)
    }

    func test_sameDishWithoutPreviousDishIsAnAddition() {
        var buffer = PlateMealBuffer()
        XCTAssertTrue(buffer.apply(.sameDish, photos: [], estimate: estimate(100), newIDs: [UUID()]).isEmpty)
        XCTAssertEqual(buffer.dishes.count, 1)
    }

    func test_sameDishReplacesOnlyTheLastDish() {
        var buffer = PlateMealBuffer()
        let a = UUID(), b = UUID()
        _ = buffer.apply(.otherDish, photos: [], estimate: estimate(100), newIDs: [a])
        _ = buffer.apply(.otherDish, photos: [], estimate: estimate(50), newIDs: [b])
        XCTAssertEqual(buffer.apply(.sameDish, photos: [], estimate: estimate(60), newIDs: [UUID()]), [b])
    }

    func test_instructionForSeveralViewsOfOneDish() {
        let text = PlateAnalyzer.instruction(imageCount: 2, sameDish: true)
        XCTAssertTrue(text.contains("même plat sous plusieurs angles"))
        XCTAssertTrue(text.contains("une seule liste"))
        XCTAssertFalse(PlateAnalyzer.instruction(imageCount: 2, sameDish: false).contains("même plat"))
        XCTAssertFalse(PlateAnalyzer.instruction(imageCount: 1, sameDish: true).contains("même plat"))
    }
}

final class PlatePhotoButtonStateTests: XCTestCase {
    func test_tapNeverGreyWithoutExplanation() {
        XCTAssertEqual(PlatePhotoButtonState.enabled.tap, .chooseSource)
        XCTAssertEqual(PlatePhotoButtonState.needsAI.tap, .explainNeedsAI)
        XCTAssertNil(PlatePhotoButtonState.disabled.tap)
        // Photothèque seule : le choix de la source s'ouvre quand même.
        XCTAssertEqual(PlatePhotoButtonState.state(cameraAvailable: false, libraryAvailable: true, claudeConnected: true).tap,
                       .chooseSource)
    }

    func test_fourCases() {
        XCTAssertEqual(PlatePhotoButtonState.state(cameraAvailable: true, libraryAvailable: true, claudeConnected: true), .enabled)
        XCTAssertEqual(PlatePhotoButtonState.state(cameraAvailable: false, libraryAvailable: true, claudeConnected: true), .enabled)
        XCTAssertEqual(PlatePhotoButtonState.state(cameraAvailable: true, libraryAvailable: true, claudeConnected: false), .needsAI)
        XCTAssertEqual(PlatePhotoButtonState.state(cameraAvailable: false, libraryAvailable: false, claudeConnected: true), .disabled)
        XCTAssertEqual(PlatePhotoButtonState.state(cameraAvailable: false, libraryAvailable: false, claudeConnected: false), .disabled)
    }
}
