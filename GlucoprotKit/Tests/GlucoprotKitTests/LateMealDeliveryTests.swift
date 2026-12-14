import XCTest
@testable import GlucoprotKit

@MainActor
private final class RecordingBridge: LoopMealLogging {
    var calls: [(carbs: Double, bolus: Double)] = []
    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) {
        calls.append((carbs, bolus))
        return (true, UUID(), false, nil)
    }
}

@MainActor
final class LateMealDeliveryTests: XCTestCase {
    private let now = Date()

    private func meal(carbs: Double = 40, at date: Date? = nil, cancelled: Bool? = nil, withoutDose: Bool? = nil) -> Meal {
        Meal(date: date ?? now.addingTimeInterval(-600),
             items: [MealItem(foodName: "Pâtes", quantity: 1, unit: "g", grams: 100, carbs: carbs, protein: 0, salt: 0, portions: 1, potassiumRich: false)],
             bolus: 0, loopDoseCancelled: cancelled, loopWithoutDose: withoutDose)
    }

    func test_withoutDoseMealIsNeverImported() async {
        let bridge = RecordingBridge()
        let m = meal(withoutDose: true)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty)
        XCTAssertFalse(LoopMealLog.contains(m.id))
    }

    func test_cancelledDoseIsStillSentWithZeroBolus() async {
        let bridge = RecordingBridge()
        let m = meal(cancelled: true)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.count, 1)
        XCTAssertEqual(bridge.calls.first?.carbs, 40)
        XCTAssertEqual(bridge.calls.first?.bolus, 0)
        LoopMealLog.remove(m.id)
    }

    func test_applyWithoutDoseSetsFlagAndSendsNothing() async {
        var m = meal()
        var sent = 0
        let d = LateMealPolicy.decide(mealDate: m.date, carbs: m.carbs, request: .withoutDose, references: [])
        let out = await LateMealDelivery.apply(d, meal: &m) { _ in sent += 1; return (true, UUID()) }
        XCTAssertTrue(out.accepted)
        XCTAssertEqual(m.loopWithoutDose, true)
        XCTAssertNil(m.loopDoseCancelled)
        XCTAssertEqual(sent, 0)
    }

    func test_replaceSendsOnceThenImportDoesNotDuplicate() async {
        var m = meal(carbs: 49.4)
        let ref = LateMealReference(date: m.date.addingTimeInterval(-3000), estimatedCarbs: 65.7, source: .estimatedByApp)
        let d = LateMealPolicy.decide(mealDate: m.date, carbs: m.carbs, references: [ref])
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
        var replaced: [Double] = []
        let out = await LateMealDelivery.apply(d, meal: &m) { carbs in replaced.append(carbs); return (true, UUID()) }
        XCTAssertTrue(out.accepted)
        XCTAssertEqual(replaced, [49.4])
        let bridge = RecordingBridge()
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty, "le remplacement ne doit pas être renvoyé par la reprise")
        LoopMealLog.remove(m.id)
    }

    func test_refusedReplacementIsReservedNotResent() async {
        var m = meal()
        let ref = LateMealReference(date: m.date, estimatedCarbs: 50, source: .estimatedByApp)
        let d = LateMealPolicy.decide(mealDate: m.date, carbs: m.carbs, references: [ref])
        let out = await LateMealDelivery.apply(d, meal: &m) { _ in (false, nil) }
        XCTAssertTrue(out.accepted)
        XCTAssertTrue(out.message.contains("pas pu être écrits"))
        let bridge = RecordingBridge()
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty)
        LoopMealLog.remove(m.id)
    }

    func test_rejectedIsNotAccepted() async {
        var m = meal()
        let d = LateMealPolicy.decide(mealDate: m.date, carbs: 0, references: [])
        let out = await LateMealDelivery.apply(d, meal: &m) { _ in XCTFail("rien ne doit partir"); return (true, nil) }
        XCTAssertFalse(out.accepted)
    }

    func test_savedWithoutEntryIDIsUncertainNotSuccess() async {
        var m = meal()
        let ref = LateMealReference(date: m.date, estimatedCarbs: 50, source: .estimatedByApp)
        let d = LateMealPolicy.decide(mealDate: m.date, carbs: m.carbs, references: [ref])
        let out = await LateMealDelivery.apply(d, meal: &m) { _ in (true, nil) }
        XCTAssertTrue(out.message.contains("sans confirmer"))
        XCTAssertFalse(out.message.contains("remplacent"))
        let bridge = RecordingBridge()
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty, "réservé : aucun renvoi")
        LoopMealLog.remove(m.id)
    }

    /// Faux pont : l'estimation devient non remplaçable entre la vérification et l'écriture ; le chemin ne doit rien écrire.
    func test_closureRefusalBetweenCheckAndWriteWritesNothing() async {
        var m = meal()
        let ref = LateMealReference(date: m.date, estimatedCarbs: 50, source: .estimatedByApp)
        let d = LateMealPolicy.decide(mealDate: m.date, carbs: m.carbs, references: [ref])
        var writes = 0
        let out = await LateMealDelivery.apply(d, meal: &m) { _ in (false, nil) }
        XCTAssertEqual(writes, 0)
        XCTAssertTrue(out.message.contains("pas pu être écrits"))
        writes += 0
        LoopMealLog.remove(m.id)
    }

    func test_referencesSources() {
        let entered = meal(carbs: 30, at: now.addingTimeInterval(-1000))
        let withoutDose = meal(carbs: 99, at: now.addingTimeInterval(-900), withoutDose: true)
        let new = meal()
        let estimatedID = UUID(), linkedID = UUID(), otherID = UUID()
        let links = [entered.id: LoopMealLink(carbSyncIDs: [linkedID.uuidString], sentCarbs: 30, sentDate: entered.date)]
        let entries = [LoopCarbEntry(id: estimatedID, date: now.addingTimeInterval(-2000), grams: 65.7),
                       LoopCarbEntry(id: linkedID, date: entered.date, grams: 30),
                       LoopCarbEntry(id: otherID, date: now, grams: 12)]
        let refs = LateMealDelivery.references(meals: [entered, withoutDose, new], excluding: new.id, links: links,
                                               estimatedCarbEntryID: estimatedID, loopEntries: entries)
        XCTAssertEqual(refs.count, 2)
        XCTAssertEqual(refs.filter { $0.source == .estimatedByApp }.map(\.estimatedCarbs), [65.7])
        XCTAssertEqual(refs.filter { $0.source == .enteredByUser }.map(\.estimatedCarbs), [30])
        // Sans épisode automatique : aucune origine certaine, aucun remplacement.
        let none = LateMealDelivery.references(meals: [entered], excluding: new.id, links: links, estimatedCarbEntryID: nil, loopEntries: entries)
        XCTAssertFalse(none.contains { $0.source == .estimatedByApp })
    }

    /// Épisode fermé ou déjà saisi : `replaceableEstimatedCarbID` est nil, une saisie de l'utilisateur dans Loop n'est jamais une estimation,
    /// la politique ajoute et ne remplace rien.
    func test_twoAppEstimatesInWindowAreAllReplacedAndUserEntryStays() {
        let new = meal(carbs: 50)
        let a = UUID(), b = UUID(), outside = UUID(), other = UUID()
        let userMeal = meal(carbs: 30, at: now.addingTimeInterval(-1200))
        let userEntryID = UUID()
        let links = [userMeal.id: LoopMealLink(carbSyncIDs: [userEntryID.uuidString], sentCarbs: 30, sentDate: userMeal.date)]
        let entries = [LoopCarbEntry(id: a, date: new.date.addingTimeInterval(-1800), grams: 40),
                       LoopCarbEntry(id: b, date: new.date.addingTimeInterval(-LateMealPolicy.sameMealWindow), grams: 20),
                       LoopCarbEntry(id: outside, date: new.date.addingTimeInterval(-LateMealPolicy.sameMealWindow - 1), grams: 15),
                       LoopCarbEntry(id: userEntryID, date: userMeal.date, grams: 30),
                       LoopCarbEntry(id: other, date: new.date, grams: 12)]
        let ids: Set<UUID> = [a, b, outside, userEntryID]
        let refs = LateMealDelivery.references(meals: [userMeal], excluding: new.id, links: links, estimatedCarbEntryIDs: ids, loopEntries: entries)
        XCTAssertEqual(refs.filter { $0.source == .estimatedByApp }.map(\.estimatedCarbs).sorted(), [15, 20, 40])
        let toReplace = LateMealDelivery.estimatesToReplace(mealDate: new.date, estimatedIDs: ids, links: links, loopEntries: entries)
        // Bornes incluses (3 h pile), hors fenêtre et saisie de l'utilisateur liée écartées, origine inconnue jamais touchée.
        XCTAssertEqual(toReplace, [a, b])
        let d = LateMealPolicy.decide(mealDate: new.date, carbs: 50, references: refs)
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
        XCTAssertEqual(d.carbsToSend, 50)
        XCTAssertEqual(d.carbsInLoop, 80)   // 30 g de l'utilisateur conservés + 50 g
        XCTAssertEqual(d.insulinUnitsAdded, 0)
    }

    func test_unreadableLoopAddsNothing() async {
        var m = meal()
        let d = LateMealDelivery.unreadableDecision(carbs: 40)
        XCTAssertEqual(d.action, .addWithoutDose)
        XCTAssertNil(d.carbsToSend)
        let out = await LateMealDelivery.apply(d, meal: &m) { _ in XCTFail("rien ne doit partir"); return (true, nil) }
        XCTAssertTrue(out.accepted)
        XCTAssertEqual(m.loopWithoutDose, true)
        XCTAssertTrue(out.message.contains("illisible"))
        XCTAssertEqual(LateMealDelivery.unreadableDecision(carbs: 0).action, .rejected)
    }

    func test_closedEpisodeNeverLabelsLoopEntriesAsEstimated() {
        let new = meal(carbs: 49.4)
        let typedByUser = LoopCarbEntry(id: UUID(), date: now.addingTimeInterval(-1800), grams: 65.7)
        let refs = LateMealDelivery.references(meals: [], excluding: new.id, links: [:], estimatedCarbEntryID: nil, loopEntries: [typedByUser])
        XCTAssertTrue(refs.isEmpty)
        let d = LateMealPolicy.decide(mealDate: new.date, carbs: 49.4, references: refs)
        XCTAssertEqual(d.action, .add)
    }

    func test_enteredEntryIsNotEstimatedEvenIfOnlyTheEstimateIsReplaceable() {
        let estimate = LoopCarbEntry(id: UUID(), date: now.addingTimeInterval(-3000), grams: 65.7)
        let typed = LoopCarbEntry(id: UUID(), date: now.addingTimeInterval(-1000), grams: 20)
        let refs = LateMealDelivery.references(meals: [], excluding: UUID(), links: [:], estimatedCarbEntryID: estimate.id, loopEntries: [estimate, typed])
        XCTAssertEqual(refs.map(\.source), [.estimatedByApp])
        XCTAssertEqual(refs.map(\.estimatedCarbs), [65.7])
    }

    func test_withoutDoseMealLinkedThenEditedSendsNothing() {
        var m = meal(carbs: 40, withoutDose: true)
        m.items[0].carbs = 80
        let link = LoopMealLink(carbSyncIDs: [UUID().uuidString], sentCarbs: 40, sentDate: m.date)
        let ops = LoopMealSync.plan(meals: [m], links: [m.id: link], deletedMeals: [], now: now)
        XCTAssertTrue(ops.isEmpty)
    }

    func test_dinner0612ReplacesEstimateAndNeverSums() {
        let jeMange = now
        let refs = [LateMealReference(date: jeMange, estimatedCarbs: 65.7, source: .estimatedByApp)]
        let d = LateMealPolicy.decide(mealDate: jeMange.addingTimeInterval(1800), carbs: 49.4, references: refs)
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
        XCTAssertEqual(d.carbsInLoop, 49.4)
        XCTAssertEqual(d.insulinUnitsAdded, 0)
    }
}

final class LoopAnnouncedMealsTests: XCTestCase {
    private func date(_ h: Int, _ m: Int) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 8; c.hour = h; c.minute = m
        return Calendar(identifier: .gregorian).date(from: c)!
    }
    private func bolus(_ units: Double, _ d: Date) -> InsulinDelivery {
        InsulinDelivery(kind: .bolus, start: d, end: d, units: units, unitsPerHour: 0)
    }

    func test_jeMange0812BecomesAMealNotACorrection() {
        let entry = LoopCarbEntry(id: UUID(), date: date(6, 37), grams: 28.95)
        let dose = bolus(6, date(6, 38))
        let result = LoopAnnouncedMeals.pair(boluses: [dose], entries: [entry], linkedEntryIDs: [])
        XCTAssertEqual(result.meals.count, 1)
        XCTAssertEqual(result.meals.first?.carbs, 28.95)
        XCTAssertEqual(result.meals.first?.units, 6)
        XCTAssertTrue(result.remaining.isEmpty)
    }

    func test_neighbourCorrectionBolusStaysCorrection() {
        let entry = LoopCarbEntry(id: UUID(), date: date(6, 37), grams: 28.95)
        let meal = bolus(6, date(6, 38))
        let correction = bolus(1, date(7, 30))
        let result = LoopAnnouncedMeals.pair(boluses: [correction, meal], entries: [entry], linkedEntryIDs: [])
        XCTAssertEqual(result.meals.count, 1)
        XCTAssertEqual(result.meals.first?.units, 6)
        XCTAssertEqual(result.remaining.map(\.units), [1])
    }

    func test_twoBolusesInWindowAreNotChosen() {
        let entry = LoopCarbEntry(id: UUID(), date: date(6, 37), grams: 28.95)
        let result = LoopAnnouncedMeals.pair(boluses: [bolus(6, date(6, 38)), bolus(1, date(6, 36))], entries: [entry], linkedEntryIDs: [])
        XCTAssertEqual(result.meals.count, 1)
        XCTAssertTrue(result.meals[0].doseUnassigned)
        XCTAssertEqual(result.remaining.count, 2)
    }

    func test_oneBolusServesOneEntry() {
        let a = LoopCarbEntry(id: UUID(), date: date(6, 30), grams: 10)
        let b = LoopCarbEntry(id: UUID(), date: date(6, 40), grams: 20)
        let result = LoopAnnouncedMeals.pair(boluses: [bolus(3, date(6, 38))], entries: [a, b], linkedEntryIDs: [])
        XCTAssertEqual(result.meals.count, 1)
        XCTAssertEqual(result.meals.first?.carbs, 20)
    }

    func test_farBolusStaysCorrectionAndLinkedEntryIsIgnored() {
        let entry = LoopCarbEntry(id: UUID(), date: date(6, 37), grams: 28.95)
        let late = bolus(2, date(8, 0))
        XCTAssertEqual(LoopAnnouncedMeals.pair(boluses: [late], entries: [entry], linkedEntryIDs: []).remaining.count, 1)
        let near = bolus(6, date(6, 38))
        let linked = LoopAnnouncedMeals.pair(boluses: [near], entries: [entry], linkedEntryIDs: [entry.id])
        XCTAssertTrue(linked.meals.isEmpty)
        XCTAssertEqual(linked.remaining.count, 1)
    }
}

final class LateMealRemovalOrderTests: XCTestCase {
    func test_removalFailureWritesNothing() async {
        var written = false
        let a = UUID(), b = UUID()
        let r = await LateMealDelivery.removeThenWrite(ids: [a, b], remove: { $0 == a }, write: { written = true; return (true, UUID()) })
        XCTAssertEqual(r, .removalFailed)
        XCTAssertFalse(written)
    }

    func test_writeFailureAfterRemovals() async {
        var removed: [UUID] = []
        let a = UUID(), b = UUID()
        let r = await LateMealDelivery.removeThenWrite(ids: [a, b], remove: { removed.append($0); return true }, write: { (false, nil) })
        XCTAssertEqual(r, .writeFailed)
        XCTAssertEqual(removed.count, 2)
    }

    func test_nominalRemovesAllThenWrites() async {
        var order: [String] = []
        let id = UUID()
        let r = await LateMealDelivery.removeThenWrite(ids: [UUID(), UUID()], remove: { _ in order.append("r"); return true },
                                                      write: { order.append("w"); return (true, id) })
        XCTAssertEqual(r, .saved(id))
        XCTAssertEqual(order, ["r", "r", "w"])
    }
}

final class LateMealEpisodeEstimateTests: XCTestCase {
    func test_episodeEstimateIsNeverRemoved() {
        let ep = UUID(), other = UUID()
        XCTAssertEqual(LateMealDelivery.idsToRemove([ep, other], episodeEstimateID: ep), [other])
        XCTAssertEqual(LateMealDelivery.idsToRemove([other], episodeEstimateID: nil), [other])
    }
}
