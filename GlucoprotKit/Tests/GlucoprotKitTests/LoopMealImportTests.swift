import XCTest
@testable import GlucoprotKit

@MainActor
private final class FakeMealBridge: LoopMealLogging {
    struct Call: Equatable { var carbs: Double; var bolus: Double }
    var calls: [Call] = []
    /// Glucides déjà présents dans Loop : aucune seconde entrée.
    var alreadyHasCarbs = false
    var refuse = false
    var createdEntries = 0
    var origins: [Bool] = []

    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String, fromAppEstimate: Bool) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) {
        origins.append(fromAppEstimate)
        return await logMealIfMissing(date: date, carbs: carbs, bolus: bolus, foodType: foodType)
    }

    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) {
        calls.append(Call(carbs: carbs, bolus: bolus))
        if refuse { return (false, nil, false, nil) }
        if alreadyHasCarbs { return (true, UUID(), true, nil) }
        createdEntries += 1
        return (true, UUID(), false, nil)
    }
}

@MainActor
final class LoopMealImportTests: XCTestCase {
    private let now = Date()

    private func meal(carbs: Double = 40, bolus: Double = 4, cancelled: Bool? = nil) -> Meal {
        Meal(date: now.addingTimeInterval(-600),
             items: [MealItem(foodName: "Pâtes", quantity: 1, unit: "g", grams: 100, carbs: carbs, protein: 0, salt: 0, portions: 1, potassiumRich: false)],
             bolus: bolus, loopDoseCancelled: cancelled)
    }

    func testCarbsAlreadyInLoopCreateNoSecondEntry() async {
        let bridge = FakeMealBridge()
        bridge.alreadyHasCarbs = true
        let m = meal()
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.createdEntries, 0)
        XCTAssertTrue(LoopMealLog.contains(m.id))
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.count, 1)
        LoopMealLog.remove(m.id)
    }

    func testLoopRefusalLeavesMealUnmarkedThenResendsWithZeroDose() async {
        let bridge = FakeMealBridge()
        bridge.refuse = true
        let m = meal(cancelled: true)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertFalse(LoopMealLog.contains(m.id))
        bridge.refuse = false
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.map(\.bolus), [0, 0])
        XCTAssertTrue(LoopMealLog.contains(m.id))
        LoopMealLog.remove(m.id)
    }

    func testCancelledDoseNeverSendsInsulin() async {
        let bridge = FakeMealBridge()
        let m = meal(cancelled: true)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls, [.init(carbs: 40, bolus: 0)])
        LoopMealLog.remove(m.id)
    }

    func testNormalMealSendsCarbsWithZeroDose() async {
        let bridge = FakeMealBridge()
        let m = meal(bolus: 4, cancelled: false)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls, [.init(carbs: 40, bolus: 0)])
        XCTAssertNil(LoopMealLog.links.byMeal[m.id]?.manualDoseSyncID)
        LoopMealLog.remove(m.id)
    }

    /// Glucides refusés après admission de la dose : la reprise renvoie les glucides seuls, jamais de dose.
    func testCarbsRefusedAfterAdmissionNeverProducesDose() async {
        let bridge = FakeMealBridge()
        bridge.refuse = true
        let m = meal(bolus: 4)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        bridge.refuse = false
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertEqual(bridge.calls.map(\.bolus), [0, 0])
        LoopMealLog.remove(m.id)
    }

    func testMealWithoutCarbsTriggersNoCall() async {
        let bridge = FakeMealBridge()
        await LoopMealImport.run(meals: [meal(carbs: 0, bolus: 4)], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty)
    }

    func testProtectionCoversWholeResumeWindow() {
        XCTAssertEqual(LoopMealImport.resumeWindow, 8 * 3600)
        XCTAssertEqual(LoopMealImport.protectionMargin, 3600)
        XCTAssertEqual(LoopMealImport.protectionDuration, LoopMealImport.resumeWindow + LoopMealImport.protectionMargin)
        XCTAssertEqual(LoopMealImport.protectionDuration, 9 * 3600)
    }

    func testFutureDatedMealIsNeverImportedEvenWhenItsTimeArrives() async {
        let bridge = FakeMealBridge()
        var m = meal()
        m.date = now.addingTimeInterval(1800)
        await LoopMealImport.run(meals: [m], now: now, bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty)
        await LoopMealImport.run(meals: [m], now: now.addingTimeInterval(3600), bridge: bridge)
        XCTAssertTrue(bridge.calls.isEmpty, "marqué traité : jamais repris automatiquement")
        LoopMealLog.remove(m.id)
    }

    func testOriginIsPassedAndUserEntryIsNotAnEstimate() async {
        let bridge = FakeMealBridge()
        let own = meal()
        var episodic = meal()
        episodic.automaticEpisodeID = UUID()
        await LoopMealImport.run(meals: [own, episodic], now: now, bridge: bridge)
        XCTAssertEqual(bridge.origins.sorted { !$0 && $1 }, [false, true])
        LoopMealLog.remove(own.id); LoopMealLog.remove(episodic.id)
    }

    func testThreeHoursExactlyIsInsideTheWindow() {
        let ref = LateMealReference(date: now, estimatedCarbs: 30)
        XCTAssertEqual(LateMealPolicy.referencesInWindow(for: now.addingTimeInterval(3 * 3600), among: [ref]).count, 1)
        XCTAssertEqual(LateMealPolicy.referencesInWindow(for: now.addingTimeInterval(-3 * 3600), among: [ref]).count, 1)
        XCTAssertEqual(LateMealPolicy.referencesInWindow(for: now.addingTimeInterval(3 * 3600 + 1), among: [ref]).count, 0)
    }
}
