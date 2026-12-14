import XCTest
@testable import LoopV4Kit

/// Dose d'un repas de Gluciprote déjà dans Loop ? Bug du 06/12/2026 : bolus de 6,9 U en cours (2,2 U passées),
/// la dose n'a pas été reconnue et une seconde dose de 6,9 U, fictive, a été notée : insuline active doublée.
final class MealDoseMatchTests: XCTestCase {
    private let meal = Date(timeIntervalSinceReferenceDate: 818_236_106)

    private func bolus(_ offset: TimeInterval, programmed: Double, delivered: Double?) -> MealDoseMatch.Bolus {
        .init(start: meal.addingTimeInterval(offset), programmed: programmed, delivered: delivered)
    }

    /// Un cas réel : bolus de la pompe en cours, 2,2 U passées sur 6,9 U programmées.
    func testBolusInProgressIsAlreadyThere() {
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(20, programmed: 6.9, delivered: 2.2)],
                                            bolusInProgress: true), .wait)
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(20, programmed: 6.9, delivered: 2.2)],
                                            bolusInProgress: false), .alreadyThere)
    }

    /// Pompe en plein bolus et rien de reconnu : on attend, jamais de dose notée pendant un bolus.
    func testNothingIsNotedWhileThePumpIsDelivering() {
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal, boluses: [], bolusInProgress: true), .wait)
    }

    func testFinishedBolusIsAlreadyThere() {
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(-60, programmed: 6.9, delivered: 6.9)],
                                            bolusInProgress: false), .alreadyThere)
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(240, programmed: 6.9, delivered: nil)],
                                            bolusInProgress: false), .alreadyThere)
    }

    /// Bolus interrompu : la pompe a délivré moins que prévu, la dose est quand même là (pas de seconde dose).
    func testInterruptedBolusIsAlreadyThere() {
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(30, programmed: 6.9, delivered: 4)],
                                            bolusInProgress: false), .alreadyThere)
    }

    /// Repas saisi dans Gluciprote seule, sans bolus de la pompe autour : la dose manque, elle est notée.
    func testMissingDoseIsNoted() {
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal, boluses: [], bolusInProgress: false), .missing)
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(-3600, programmed: 6.9, delivered: 6.9)],
                                            bolusInProgress: false), .missing, "bolus d'une heure avant : un autre repas")
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(30, programmed: 2, delivered: 2)],
                                            bolusInProgress: false), .missing, "autre dose : pas celle du repas")
        XCTAssertEqual(MealDoseMatch.decide(units: 6.9, mealDate: meal,
                                            boluses: [bolus(30, programmed: 10, delivered: 6.9)],
                                            bolusInProgress: false), .missing, "bolus de 10 U interrompu : pas ce repas")
    }
}
