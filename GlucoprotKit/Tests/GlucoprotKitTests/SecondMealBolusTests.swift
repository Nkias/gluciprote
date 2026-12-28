import XCTest
@testable import GlucoprotKit

/// V104 : repas saisi refusé par Loop, et écran Bolus du second repas fermé sans enregistrer.
@MainActor
final class SecondMealBolusTests: XCTestCase {
    private let splitText = "Ce repas a déjà un bolus en plusieurs envois : 5 U. Aucune dose n'est ajoutée."
    private let secondMealText = "Un repas a déjà été saisi il y a moins de 30 min."
    private let bridge = BareBridge()
    private let store = Store()
    private var savedMeals: [Meal] = []
    private let meal = Meal(date: .now, items: [MealItem(foodName: "Riz", quantity: 1, unit: "g", grams: 100, carbs: 40, protein: 0, salt: 0,
                                                         portions: 1, potassiumRich: false)], bolus: 0)

    override func setUp() async throws {
        AlcoholReminder.isSilencedForTests = true
        savedMeals = store.meals
        store.meals.append(meal)
    }

    override func tearDown() async throws {
        store.meals = savedMeals
        LoopMealLog.remove(meal.id)
        EnteredMealDelivery.persisted = nil
        EnteredMealDelivery.secondMealID = nil
        EnteredMealDelivery.secondMealDeadline = nil
        EnteredMealDelivery.secondMealScreen = nil
        AlcoholReminder.isSilencedForTests = false
    }

    /// Saisie arrivée au bout des 12 s : Loop répond `answer`.
    private func refused(_ answer: String) async throws -> EnteredMealDelivery {
        bridge.enteredMealAnswer = answer
        let delivery = EnteredMealDelivery()
        delivery.start(meal: meal, units: 5, carbs: 40, foodType: "🍽", bridge: bridge, store: store,
                       startedAt: .now.addingTimeInterval(-13))
        for _ in 0..<100 where delivery.message == nil { try await Task.sleep(for: .milliseconds(20)) }
        return delivery
    }

    private var saved: Meal? { store.meals.first { $0.id == meal.id } }

    /// Duo ou carré déjà lancé pour ce repas : le motif reste affiché et ce que la pompe a confirmé revient sur le repas.
    func testMealAlreadyCoveredKeepsTheReasonAndTheUnits() async throws {
        bridge.delivered = 2.5
        let delivery = try await refused(splitText)
        XCTAssertEqual(delivery.message, splitText + " Glucides enregistrés dans Loop.")
        XCTAssertFalse(delivery.asksSecondMeal)
        XCTAssertEqual(saved?.enteredRequestUnits, 2.5)
        XCTAssertNil(saved?.loopDoseCancelled)
        XCTAssertFalse(LoopMealLog.contains(meal.id), "glucides libérés")
    }

    /// Écran du second repas : duo lancé puis fermé sans enregistrer. Jamais « Aucune insuline envoyée » : le duo est la dose du repas.
    func testSplitLaunchedFromTheSecondMealScreenIsItsDose() async throws {
        let delivery = try await refused(secondMealText)
        XCTAssertTrue(delivery.asksSecondMeal)
        XCTAssertTrue(LoopMealLog.contains(meal.id), "glucides retenus jusqu'à la réponse")
        delivery.answerSecondMeal(true)
        XCTAssertEqual(EnteredMealDelivery.secondMealScreen, meal.id)
        bridge.splitDose = splitText
        bridge.delivered = 2.5
        try XCTUnwrap(bridge.closeSecondMealBolus)(nil, nil)
        XCTAssertEqual(delivery.message, splitText + " Glucides enregistrés dans Loop.")
        XCTAssertEqual(saved?.enteredRequestUnits, 2.5)
        XCTAssertNil(saved?.loopDoseCancelled)
        XCTAssertFalse(LoopMealLog.contains(meal.id))
        XCTAssertNil(EnteredMealDelivery.secondMealScreen)
    }

    /// Fermé sans rien lancer : aucune dose, et c'est dit, comme avant.
    func testClosedWithoutAnyDoseStillSaysSo() async throws {
        let delivery = try await refused(secondMealText)
        delivery.answerSecondMeal(true)
        try XCTUnwrap(bridge.closeSecondMealBolus)(nil, nil)
        XCTAssertEqual(delivery.message, EnteredMealPolicy.noInsulinCarbsInLoopText)
        XCTAssertEqual(saved?.loopDoseCancelled, true)
        XCTAssertFalse(LoopMealLog.contains(meal.id))
    }

    /// App fermée pendant cet écran : ses glucides ne restent pas retenus pour toujours. Écran encore ouvert : on n'y touche pas.
    func testAppClosedDuringTheScreenReleasesTheCarbs() async throws {
        let delivery = try await refused(secondMealText)
        delivery.answerSecondMeal(true)
        delivery.resumePending(bridge: bridge, store: store)
        XCTAssertTrue(LoopMealLog.contains(meal.id), "écran ouvert : le repas attend sa réponse")
        XCTAssertEqual(EnteredMealDelivery.secondMealScreen, meal.id)
        let relaunched = EnteredMealDelivery()
        relaunched.resumePending(bridge: bridge, store: store)
        XCTAssertFalse(LoopMealLog.contains(meal.id), "la reprise envoie ses glucides, bolus 0")
        XCTAssertNil(EnteredMealDelivery.secondMealScreen)
        XCTAssertTrue(relaunched.message?.contains("vérifie la dose partie") == true, relaunched.message ?? "nil")
    }
}
