import XCTest
@testable import GlucoprotKit

@MainActor
private final class FakeMealJournal: LoopMealLogging {
    var carbs: [Double] = []
    var insulin: [Double] = []
    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) {
        self.carbs.append(carbs)
        insulin.append(bolus)
        return (true, UUID(), false, nil)
    }
}

@MainActor
final class MealHistoryReplayTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func meal(_ grams: [Double], minutes: Int = 0) -> Meal {
        let items = grams.map { g in
            MealItem(foodName: "Exemple", quantity: 1, unit: "g", grams: 100, carbs: g,
                     protein: 0, salt: 0, portions: 1, potassiumRich: false)
        }
        return Meal(date: now.addingTimeInterval(Double(minutes) * 60), items: items, bolus: 0)
    }

    func testManualEntryAndSnackAreKeptOnTwoImports() async {
        let prior = meal([40], minutes: -25), snack = meal([12], minutes: -65)
        var draft = meal([32, 18])
        let bridge = FakeMealJournal()
        let rows = [prior, snack, draft]
        defer { for row in rows { LoopMealLog.remove(row.id) } }
        let visible = MealHistoryContext.nearby(rows, at: now, excluding: draft.id, editor: true)
        XCTAssertEqual(visible.map(\.id), [prior.id, snack.id])
        let refs = LateMealDelivery.references(meals: rows, excluding: draft.id, links: [:], estimatedCarbEntryID: nil, loopEntries: [])
        let decision = LateMealPolicy.decide(mealDate: now, carbs: draft.carbs, references: refs)
        XCTAssertEqual(decision.carbsInLoop, 102)
        let outcome = await LateMealDelivery.apply(decision, meal: &draft) { _ in
            XCTFail("Une saisie manuelle ne doit pas être écrasée")
            return (false, nil)
        }
        XCTAssertTrue(outcome.accepted)
        for _ in 0..<2 { await LoopMealImport.run(meals: [prior, snack, draft], now: now, bridge: bridge) }
        XCTAssertEqual(bridge.carbs, [40,12,50])
        XCTAssertEqual(bridge.insulin, [0,0,0])
    }

    func testAnnouncementReplacementPreservesSnackAndIsNotReplayed() async {
        let snack = meal([12], minutes: -65)
        var draft = meal([32,18])
        let bridge = FakeMealJournal()
        defer { LoopMealLog.remove(snack.id); LoopMealLog.remove(draft.id) }
        let estimate = LoopCarbEntry(id: UUID(), date: now.addingTimeInterval(-1500), grams: 40)
        let refs = LateMealDelivery.references(meals: [snack], excluding: draft.id, links: [:], estimatedCarbEntryID: estimate.id, loopEntries: [estimate])
        let decision = LateMealPolicy.decide(mealDate: now, carbs: draft.carbs, references: refs)
        XCTAssertEqual(decision.carbsInLoop, 62)
        var replacements: [Double] = []
        let outcome = await LateMealDelivery.apply(decision, meal: &draft) { grams in
            replacements.append(grams)
            return (true, estimate.id)
        }
        XCTAssertTrue(outcome.accepted)
        for _ in 0..<2 { await LoopMealImport.run(meals: [snack, draft], now: now, bridge: bridge) }
        XCTAssertEqual(replacements, [50])
        XCTAssertEqual(bridge.carbs, [12])
        XCTAssertEqual(bridge.insulin, [0])
    }

    func testNoAutomaticRetryIfReplacementLacksConfirmation() async {
        var draft = meal([32,18])
        defer { LoopMealLog.remove(draft.id) }
        let prior = LateMealReference(date: now.addingTimeInterval(-1500), estimatedCarbs: 40, source: .estimatedByApp)
        let decision = LateMealPolicy.decide(mealDate: now, carbs: draft.carbs, references: [prior])
        let outcome = await LateMealDelivery.apply(decision, meal: &draft) { _ in (true, nil) }
        XCTAssertTrue(outcome.message.contains("sans confirmer"))
        let bridge = FakeMealJournal()
        for _ in 0..<2 { await LoopMealImport.run(meals: [draft], now: now, bridge: bridge) }
        XCTAssertTrue(bridge.carbs.isEmpty)
        XCTAssertTrue(bridge.insulin.isEmpty)
    }

    func testNearbyWindowDoesNotAssociateCorrectionsOrHistoryOnly() async {
        var local = meal([10], minutes: -10)
        local.loopWithoutDose = true
        let boundary = meal([25], minutes: -180), future = meal([5], minutes: 1)
        let rows = [meal([0], minutes: -2), local, boundary, future, meal([20], minutes: -181)]
        XCTAssertEqual(MealHistoryContext.nearby(rows, at: now, excluding: nil, editor: false).map(\.id), [boundary.id])
        XCTAssertEqual(MealHistoryContext.nearby(rows, at: now, excluding: nil, editor: true).map(\.id), [future.id,boundary.id])
    }
}

#if targetEnvironment(simulator)
import SwiftUI
extension MealHistoryReplayTests {
    func testReviewComparesOnlyExplicitMeal() async {
        let earlier = meal([40], minutes: -25), snack = meal([10], minutes: -60)
        let entries = [snack, earlier]
        var state = MealPhotoReviewState()
        state.choose(.update)
        XCTAssertNil(state.comparison(in: entries, draft: 55))
        state.select(earlier.id, in: entries)
        for draft in [30.0, 40, 55] {
            XCTAssertEqual(state.comparison(in: entries, draft: draft), "Glucides enregistrés  \(earlier.carbs.fr()) g\nBrouillon actuel  \(draft.fr()) g")
        }
        XCTAssertNil(state.comparison(in: [snack], draft: 55))
        state.choose(.separate)
        XCTAssertNil(state.comparison(in: entries, draft: 55))
    }

    func testPhotoReviewStatesAndRendering() async throws {
        let earlier = meal([40], minutes: -25), snack = meal([10], minutes: -60)
        let entries = [earlier, snack]
        var state = MealPhotoReviewState()
        func render(_ name: String, _ view: MealPhotoReviewPreview) throws {
            let frame = view.padding().frame(width: 350).background(Color.white)
                .environment(\.colorScheme, .light).environment(\.locale, Locale(identifier: "fr_FR"))
            let image = try XCTUnwrap(ImageRenderer(content: frame).uiImage)
            XCTAssertGreaterThan(image.size.height, 60)
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        state.choose(.update)
        state.select(earlier.id, in: entries)
        XCTAssertEqual(state.selected, earlier.id)
        try render("V100-repas-existant", MealPhotoReviewPreview(entries: entries, draftGrams: 55, review: state))
        state.choose(.separate)
        XCTAssertNil(state.selected)
        state.select(snack.id, in: entries)
        XCTAssertNil(state.selected)
        try render("V100-nouvel-apport", MealPhotoReviewPreview(entries: entries, draftGrams: 55, review: state))
        state.choose(.update)
        state.select(earlier.id, in: [earlier, earlier])
        XCTAssertNil(state.selected)
        state.select(earlier.id, in: [])
        XCTAssertNil(state.selected)
        try render("V100-historique-absent", MealPhotoReviewPreview(entries: [], review: state))
        state.choose(nil)
        XCTAssertNil(state.choice)
    }

    func testPhotoShortcutAndManualEntry() async {
        for available in [true, false] {
            for shortcut in [true, false] {
                XCTAssertEqual(FoodPicker.opensPhoto(available: available, shortcut: shortcut, alreadyOpened: false), available)
            }
        }
        XCTAssertFalse(FoodPicker.opensPhoto(available: true, shortcut: true, alreadyOpened: true))
        XCTAssertTrue(FoodPicker.opensPhoto(available: true, shortcut: false, alreadyOpened: true))
    }
}
#endif
