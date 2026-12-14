import XCTest
@testable import GlucoprotKit

final class LateMealPolicyTests: XCTestCase {
    private let jeMange = Date(timeIntervalSince1970: 1_765_048_380) // instant fixe, sans horloge réelle
    private var reference: LateMealReference { LateMealReference(date: jeMange, estimatedCarbs: 65.7, source: .estimatedByApp) }

    func test_dinner0612ReplacesNeverSums() {
        let d = LateMealPolicy.decide(mealDate: jeMange.addingTimeInterval(-600), carbs: 49.4, references: [reference])
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
        XCTAssertEqual(d.carbsInLoop, 49.4)
        XCTAssertNotEqual(d.carbsInLoop, 115.1)
        XCTAssertEqual(d.insulinUnitsAdded, 0)
        XCTAssertTrue(d.message.contains("remplacent"))
    }

    func test_exactlyThreeHoursReplaces() {
        let d = LateMealPolicy.decide(mealDate: jeMange.addingTimeInterval(3 * 3600), carbs: 30, references: [reference])
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
    }

    func test_threeHoursOneMinuteAdds() {
        let d = LateMealPolicy.decide(mealDate: jeMange.addingTimeInterval(3 * 3600 + 60), carbs: 30, references: [reference])
        XCTAssertEqual(d.action, .add)
        XCTAssertEqual(d.carbsToSend, 30)
    }

    func test_enteredThenEnteredAdds() {
        let apero = LateMealReference(date: jeMange, estimatedCarbs: 30, source: .enteredByUser)
        let d = LateMealPolicy.decide(mealDate: jeMange.addingTimeInterval(1800), carbs: 60, references: [apero])
        XCTAssertEqual(d.action, .add)
        XCTAssertEqual(d.carbsToSend, 60)
        XCTAssertEqual(d.carbsInLoop, 90)
        XCTAssertEqual(d.insulinUnitsAdded, 0)
    }

    func test_unknownSourceAdds() {
        let r = LateMealReference(date: jeMange, estimatedCarbs: 30)
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 60, references: [r])
        XCTAssertEqual(d.action, .add)
        XCTAssertEqual(d.carbsInLoop, 90)
        XCTAssertEqual(d.insulinUnitsAdded, 0)
    }

    func test_otherMomentAndNoReferenceAdd() {
        XCTAssertEqual(LateMealPolicy.decide(mealDate: jeMange, carbs: 20, references: []).action, .add)
    }

    func test_withoutDoseSendsNothing() {
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 49.4, request: .withoutDose, references: [reference])
        XCTAssertEqual(d.action, .addWithoutDose)
        XCTAssertNil(d.carbsToSend)
        XCTAssertNil(d.carbsInLoop)
        XCTAssertEqual(d.insulinUnitsAdded, 0)
    }

    func test_defaultRequestIsNeverWithoutDose() {
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 10, references: [reference])
        XCTAssertNotEqual(d.action, .addWithoutDose)
    }

    func test_closestReferenceChosen() {
        let far = LateMealReference(date: jeMange.addingTimeInterval(-7200), estimatedCarbs: 10)
        XCTAssertEqual(LateMealPolicy.sameMomentReference(for: jeMange, among: [far, reference]), reference)
    }

    func test_mixedEstimateAndEntryInWindow() {
        let apero = LateMealReference(date: jeMange.addingTimeInterval(-600), estimatedCarbs: 30, source: .enteredByUser)
        let auto = LateMealReference(date: jeMange.addingTimeInterval(-3000), estimatedCarbs: 65.7, source: .estimatedByApp)
        // La saisie est la plus proche, l'estimation reste dans la fenêtre : elle est remplacée, la saisie reste.
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 60, references: [auto, apero])
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
        XCTAssertEqual(d.carbsToSend, 60)
        XCTAssertEqual(d.carbsInLoop, 90)
        XCTAssertEqual(d.insulinUnitsAdded, 0)
    }

    func test_mixedEstimateAndUnknownInWindow() {
        let inconnue = LateMealReference(date: jeMange, estimatedCarbs: 20)
        let auto = LateMealReference(date: jeMange.addingTimeInterval(-3 * 3600), estimatedCarbs: 50, source: .estimatedByApp)
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 40, references: [inconnue, auto])
        XCTAssertEqual(d.action, .replaceEstimatedCarbs)
        XCTAssertEqual(d.carbsInLoop, 60)
    }

    func test_estimateJustOutsideWindowIsKept() {
        let auto = LateMealReference(date: jeMange.addingTimeInterval(-(3 * 3600 + 1)), estimatedCarbs: 50, source: .estimatedByApp)
        let saisie = LateMealReference(date: jeMange, estimatedCarbs: 30, source: .enteredByUser)
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 60, references: [auto, saisie])
        XCTAssertEqual(d.action, .add)
        XCTAssertEqual(d.carbsInLoop, 90)
    }

    func test_twoEntriesSum() {
        let a = LateMealReference(date: jeMange.addingTimeInterval(-900), estimatedCarbs: 30, source: .enteredByUser)
        let b = LateMealReference(date: jeMange.addingTimeInterval(-300), estimatedCarbs: 10, source: .unknown)
        let d = LateMealPolicy.decide(mealDate: jeMange, carbs: 60, references: [a, b])
        XCTAssertEqual(d.action, .add)
        XCTAssertEqual(d.carbsInLoop, 100)
    }

    func test_invalidCarbsRejected() {
        for bad in [0.0, -5, -0.1, .nan, .infinity, -.infinity] {
            for request in [LateMealRequest.standard, .withoutDose] {
                let d = LateMealPolicy.decide(mealDate: jeMange, carbs: bad, request: request, references: [reference])
                XCTAssertEqual(d.action, .rejected, "\(bad)")
                XCTAssertNil(d.carbsToSend)
                XCTAssertNil(d.carbsInLoop)
                XCTAssertEqual(d.insulinUnitsAdded, 0)
            }
        }
    }
}
