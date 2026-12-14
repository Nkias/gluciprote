import XCTest
@testable import GlucoprotKit

@MainActor
private final class FakeCarbsBridge: LoopMealLogging {
    var calls: [(carbs: Double, bolus: Double)] = []
    var existingEntry = false
    var refuse = false
    var created = 0

    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) {
        calls.append((carbs, bolus))
        if refuse { return (false, nil, false, nil) }
        if existingEntry { return (true, UUID(), true, nil) }
        created += 1
        return (true, UUID(), false, nil)
    }
}

@MainActor
final class EnteredMealCarbsTests: XCTestCase {
    private let now = Date()

    private func meal() -> Meal {
        Meal(date: now.addingTimeInterval(-60),
             items: [MealItem(foodName: "Riz", quantity: 1, unit: "g", grams: 100, carbs: 50, protein: 0, salt: 0, portions: 1, potassiumRich: false)],
             bolus: 0)
    }

    func testResumeSkipsMealInCountdown() async {
        let bridge = FakeCarbsBridge()
        let m = meal()
        EnteredMealCarbs.reserve(m.id)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty)
        EnteredMealCarbs.release(m.id)
    }

    func testAfterAdmissionExistingEntryCreatesNoSecondOne() async {
        let bridge = FakeCarbsBridge()
        bridge.existingEntry = true
        let m = meal()
        let sent = await EnteredMealCarbs.sendAfterAdmission(meal: m, carbs: 50, foodType: "🍽", bridge: bridge)
        XCTAssertTrue(sent)
        XCTAssertEqual(bridge.created, 0)
        XCTAssertEqual(bridge.calls.map(\.bolus), [0])
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.count, 1, "le repas reste inscrit : aucun second envoi")
        EnteredMealCarbs.release(m.id)
    }

    func testAfterAdmissionSendsCarbsOnceThenResumeSendsNothing() async {
        let bridge = FakeCarbsBridge()
        let m = meal()
        EnteredMealCarbs.reserve(m.id)
        _ = await EnteredMealCarbs.sendAfterAdmission(meal: m, carbs: 50, foodType: "🍽", bridge: bridge)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.created, 1)
        XCTAssertEqual(bridge.calls.count, 1)
        EnteredMealCarbs.release(m.id)
    }

    func testRefusalAfterAdmissionReleasesMealForOneResend() async {
        let bridge = FakeCarbsBridge()
        bridge.refuse = true
        let m = meal()
        EnteredMealCarbs.reserve(m.id)
        let sent = await EnteredMealCarbs.sendAfterAdmission(meal: m, carbs: 50, foodType: "🍽", bridge: bridge)
        XCTAssertFalse(sent)
        XCTAssertFalse(LoopMealLog.contains(m.id))
        bridge.refuse = false
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.created, 1)
        XCTAssertEqual(bridge.calls.map(\.bolus), [0, 0])
        EnteredMealCarbs.release(m.id)
    }

    /// Annulation, refus, expiration et changement de mode passent tous par `sendCarbsNow` puis `markLoopDoseCancelled`.
    func testEveryNoDoseOutcomeReleasesCarbsExactlyOnce() async {
        let outcomes: [EnteredMealPolicy.NoDoseOutcome] = [.cancelled, .refused, .expired, .loopModeChanged,
                                                           .secondMealNo, .secondMealTimeout]
        for outcome in outcomes {
            guard case .sendCarbsNow = EnteredMealPolicy.carbsDecision(for: outcome, now: now) else {
                XCTFail("\(outcome) doit libérer les glucides"); continue
            }
            let bridge = FakeCarbsBridge()
            let m = meal()
            EnteredMealCarbs.reserve(m.id)
            // `markLoopDoseCancelled` libère le repas par cet appel (le Store réel n'est pas touché par les tests).
            EnteredMealCarbs.release(m.id)
            await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
            await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
            XCTAssertEqual(bridge.calls.map(\.bolus), [0], "\(outcome)")
            EnteredMealCarbs.release(m.id)
        }
    }

    func testSecondMealQuestionKeepsCarbsHeld() async {
        guard case .waitForAnswer = EnteredMealPolicy.carbsDecision(for: .secondMealAsked, now: now) else {
            return XCTFail("la question second repas retient les glucides")
        }
        let bridge = FakeCarbsBridge()
        let m = meal()
        EnteredMealCarbs.reserve(m.id)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty)
        EnteredMealCarbs.release(m.id)
    }

    func testSecondMealWithoutDoseIsCancelledReleasedAndCarbsSentOnce() async {
        let bridge = FakeCarbsBridge()
        var meals = [meal()]
        let id = meals[0].id
        EnteredMealCarbs.reserve(id)
        EnteredMealCarbs.settleSecondMealBolus(mealID: id, dose: nil, carbID: nil, meals: &meals)
        XCTAssertEqual(meals[0].loopDoseCancelled, true)
        XCTAssertFalse(LoopMealLog.contains(id))
        await LoopMealImport.run(meals: meals, now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.count, 1)
        XCTAssertEqual(bridge.calls.first?.bolus, 0)
        LoopMealLog.remove(id)
    }

    func testSecondMealDoseWithoutCarbIDKeepsDoseAndReleases() async {
        let bridge = FakeCarbsBridge()
        bridge.existingEntry = true
        var meals = [meal()]
        let id = meals[0].id
        EnteredMealCarbs.reserve(id)
        EnteredMealCarbs.settleSecondMealBolus(mealID: id, dose: 3, carbID: nil, meals: &meals)
        XCTAssertEqual(meals[0].bolus, 3)
        XCTAssertFalse(LoopMealLog.contains(id))
        await LoopMealImport.run(meals: meals, now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.map(\.bolus), [0])
        XCTAssertEqual(bridge.created, 0)
        LoopMealLog.remove(id)
    }

    func testSecondMealDoseWithCarbIDStaysLinked() {
        var meals = [meal()]
        let id = meals[0].id
        EnteredMealCarbs.reserve(id)
        EnteredMealCarbs.settleSecondMealBolus(mealID: id, dose: 3, carbID: UUID(), meals: &meals)
        XCTAssertTrue(LoopMealLog.contains(id))
        LoopMealLog.remove(id)
    }

    func testSecondMealAbsentFromStoreStillReleases() {
        var meals: [Meal] = []
        let id = UUID()
        EnteredMealCarbs.reserve(id)
        EnteredMealCarbs.settleSecondMealBolus(mealID: id, dose: nil, carbID: nil, meals: &meals)
        XCTAssertFalse(LoopMealLog.contains(id))
    }
}
