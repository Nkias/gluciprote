import XCTest
@testable import GlucoprotKit

/// Simulateur glucides et insuline (V102, point 1). Toutes les valeurs sont fictives.
final class MealSimulationTests: XCTestCase {
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: hour, minute: minute))!
    }

    private func settings() -> Settings {
        var settings = Settings()
        settings.carbRatio = 10
        settings.carbRatioSegments = [CarbRatioSegment(startMinutes: 18 * 60, grams: 6)]
        settings.sensitivity = 40
        settings.targetGlucose = 110
        return settings
    }

    private func input(glucose: Double? = 120, carbs: Double = 0, units: Double? = 0, lead: Int = 0,
                       start: Date? = nil) -> MealSimulation.Input {
        let start = start ?? at(12)
        return .init(now: start, start: start, glucose: glucose, carbs: carbs, units: units,
                     insulinLeadMinutes: lead, activeInsulin: 0)
    }

    private func meal(carbs: Double, bolus: Double, at date: Date) -> Meal {
        let item = MealItem(foodName: "Test", quantity: 100, unit: "g", grams: 100, carbs: carbs, protein: 0, salt: 0,
                            kcal: 0, fat: 0, satFat: nil, fiber: nil, tracking: nil, portions: 1, potassiumRich: false, alcohol: nil)
        return Meal(date: date, items: [item], glucose: nil, bolus: bolus, moment: .lunch)
    }

    func testLoopHourSettingsWithFallback() {
        let base = settings()
        let loop = MealSimulation.settings(base, hour: LoopHourTherapy(sensitivity: 50, target: 100))
        XCTAssertEqual(loop.sensitivity, 50)
        XCTAssertEqual(loop.targetGlucose, 100)
        XCTAssertEqual(MealSimulation.settings(base, hour: nil), base)
        XCTAssertEqual(MealSimulation.settings(base, hour: LoopHourTherapy(target: 100)).sensitivity, 40)
    }

    func testCarbsOnly() {
        let output = MealSimulation.run(input(carbs: 30), settings: settings())
        XCTAssertEqual(output.points.count, 241)
        XCTAssertEqual(output.carbRise, 120)
        XCTAssertEqual(output.insulinFall, 0)
        XCTAssertEqual(output.points[0].value, 120)
        XCTAssertEqual(output.points[10].value, 120, accuracy: 1e-9, "délai d'absorption de Loop")
        XCTAssertTrue(zip(output.points, output.points.dropFirst()).allSatisfy { $0.value <= $1.value + 1e-9 })
        XCTAssertGreaterThan(output.final!.value, 225)
        XCTAssertLessThanOrEqual(output.final!.value, 240)
        XCTAssertNil(output.firstLow)
    }

    func testInsulinOnlyFollowsTheCurve() {
        let settings = settings()
        let output = MealSimulation.run(input(glucose: 200, units: 2), settings: settings)
        XCTAssertEqual(output.insulinFall, 80)
        let expected = 200 - 80 * (1 - settings.insulinCurve(at: at(12)).remaining(3600))
        XCTAssertEqual(output.points[60].value, expected, accuracy: 1e-9)
        XCTAssertEqual(output.peak?.minute, 0)
        XCTAssertEqual(output.lowest?.minute, 240)
    }

    func testInsulinBeforeAndAfterTheMeal() {
        let together = MealSimulation.run(input(carbs: 40, units: 1), settings: settings())
        let before = MealSimulation.run(input(carbs: 40, units: 1, lead: 20), settings: settings())
        let after = MealSimulation.run(input(carbs: 40, units: 1, lead: -20), settings: settings())
        XCTAssertLessThan(before.peak!.value, together.peak!.value)
        XCTAssertGreaterThan(after.peak!.value, together.peak!.value)
        XCTAssertEqual(before.points[30].value, MealSimulation.run(input(units: 1), settings: settings()).points[30].value,
                       accuracy: 1e-9, "le repas, 20 min plus tard, ne monte pas encore")
    }

    func testActiveValuesAndStartFromZero() {
        var value = input(glucose: 150)
        value.meals = [meal(carbs: 40, bolus: 4, at: at(11))]
        value.activeInsulin = 3
        let settings = settings()
        let output = MealSimulation.run(value, settings: settings)
        XCTAssertEqual(output.activeInsulin!, 3, accuracy: 1e-9)
        XCTAssertGreaterThan(output.activeCarbs, 0)
        XCTAssertNotEqual(output.final!.value, 150)

        value.startsFromZero = true
        value.activeInsulin = nil
        let zero = MealSimulation.run(value, settings: settings)
        XCTAssertEqual(zero.activeInsulin, 0)
        XCTAssertEqual(zero.activeCarbs, 0)
        XCTAssertTrue(zero.points.allSatisfy { abs($0.value - 150) < 1e-9 })
    }

    func testActiveInsulinDecaysFromTheKnownValue() {
        let settings = settings()
        for meals in [[], [meal(carbs: 0, bolus: 1, at: at(11))]] {
            let now = MealSimulation.activeInsulin(at: at(12), now: at(12), known: 3, meals: meals, settings: settings)
            let later = MealSimulation.activeInsulin(at: at(13), now: at(12), known: 3, meals: meals, settings: settings)
            XCTAssertEqual(now, 3, accuracy: 1e-9)
            XCTAssertLessThan(later, now)
            XCTAssertGreaterThan(later, 0)
        }
    }

    func testAlertUnder80() {
        let output = MealSimulation.run(input(glucose: 100, units: 2), settings: settings())
        XCTAssertNotNil(output.firstLow)
        XCTAssertLessThan(output.firstLow!.value, 80)
        XCTAssertGreaterThanOrEqual(output.points[output.firstLow!.minute - 1].value, 80)
        XCTAssertNil(MealSimulation.run(input(glucose: 200, units: 1), settings: settings()).firstLow)
    }

    func testMmolGivesTheSameCurve() {
        var mmol = settings()
        mmol.glucoseUnit = .mmol
        mmol.sensitivity = 40 / 18.0
        mmol.targetGlucose = 110 / 18.0
        let a = MealSimulation.run(input(glucose: 100, carbs: 20, units: 4), settings: settings())
        let b = MealSimulation.run(input(glucose: 100 / 18.0, carbs: 20, units: 4), settings: mmol)
        for (x, y) in zip(a.points, b.points) { XCTAssertEqual(x.value / 18.0, y.value, accuracy: 1e-9) }
        XCTAssertNotNil(a.firstLow)
        XCTAssertEqual(a.firstLow?.minute, b.firstLow?.minute)
    }

    func testSettingsFollowTheChosenHour() {
        let lunch = MealSimulation.run(input(carbs: 30, start: at(12)), settings: settings())
        let dinner = MealSimulation.run(input(carbs: 30, start: at(19)), settings: settings())
        XCTAssertEqual(lunch.carbRise, 120)
        XCTAssertEqual(dinner.carbRise, 200)
        XCTAssertGreaterThan(dinner.final!.value, lunch.final!.value)

        var dated = settings()
        dated.insulinActions = [
            InsulinActionEntry(date: .distantPast, durationMinutes: 300, peakMinutes: 75, delayMinutes: 10),
            InsulinActionEntry(date: at(18), durationMinutes: 420, peakMinutes: 90, delayMinutes: 10),
        ]
        let before = MealSimulation.run(input(glucose: 200, units: 2, start: at(12)), settings: dated)
        let later = MealSimulation.run(input(glucose: 200, units: 2, start: at(19)), settings: dated)
        XCTAssertLessThan(before.final!.value, later.final!.value)
    }

    func testUnknownValuesAreNeverZero() {
        var unknown = input(carbs: 30, units: 2)
        unknown.activeInsulin = nil
        let output = MealSimulation.run(unknown, settings: settings())
        XCTAssertNil(output.activeInsulin)
        XCTAssertTrue(output.points.isEmpty)
        XCTAssertNil(output.final)
        XCTAssertTrue(MealSimulation.run(input(glucose: nil, units: 2), settings: settings()).points.isEmpty)
        XCTAssertTrue(MealSimulation.run(input(units: nil), settings: settings()).points.isEmpty)
        XCTAssertNil(MealSimulation.mealScreenDose(carbs: 30, glucose: 120, resugar: false, insulinOnBoard: nil,
                                                   meals: [], settings: settings(), at: at(12)))
        XCTAssertNil(MealSimulation.mealScreenDose(carbs: 30, glucose: nil, resugar: false, insulinOnBoard: 0,
                                                   meals: [], settings: settings(), at: at(12)))
    }

    func testDoseMatchesTheMealScreen() {
        var settings = settings()
        settings.maxBolus = 6
        settings.suspendThreshold = 85
        let meals = [meal(carbs: 40, bolus: 4, at: at(11))]
        for (glucose, resugar) in [(180.0, false), (60, false), (80, false), (180, true), (400, false)] {
            let screen = BolusCalculator.compute(
                carbs: 45, glucose: glucose, settings: settings, at: at(12), resugar: resugar, insulinOnBoard: 2,
                carbsOnBoard: GlucoseModel.carbsOnBoard(meals: meals, at: at(12)),
                carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: meals, at: at(12), settings: settings))
            XCTAssertEqual(MealSimulation.mealScreenDose(carbs: 45, glucose: glucose, resugar: resugar, insulinOnBoard: 2,
                                                         meals: meals, settings: settings, at: at(12)), screen)
        }
    }

    func testChosenHourIsNowOrLater() {
        let now = at(14)
        XCTAssertEqual(MealSimulation.resolvedStart(now, now: now), now)
        XCTAssertEqual(MealSimulation.resolvedStart(at(19), now: now), at(19))
        XCTAssertEqual(MealSimulation.resolvedStart(at(13, 50), now: now), at(13, 50))
        XCTAssertEqual(MealSimulation.resolvedStart(at(12), now: now), at(12).addingTimeInterval(86400))
    }
}
