import XCTest
@testable import GlucoprotKit

final class NutritionGoalsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func profile(_ weight: Double, _ height: Double, _ activity: ActivityLevel = .light) -> Settings {
        var s = Settings()
        s.weightKg = weight; s.heightCm = height; s.sex = .male
        s.birthYear = 1980
        s.activity = activity
        return s
    }

    func testFatDefaultIs70gAt1800kcal() {
        var s = Settings()
        s.calorieGoalOverride = 1800
        XCTAssertEqual(NutritionGoals.fatMax(s, now: now), 70, accuracy: 1e-9)
    }

    func testWithoutProfileDefaults() {
        let s = Settings()
        XCTAssertNil(NutritionGoals.calorieGoal(s, now: now))
        XCTAssertEqual(NutritionGoals.fatMax(s, now: now), 70)
        XCTAssertEqual(NutritionGoals.satFatMax(s, now: now), 20)
    }

    func testSatFatMatchesV98ForThreeProfiles() {
        for (w, h) in [(60.0, 160.0), (80, 178), (105, 190)] {
            let s = profile(w, h)
            XCTAssertNotNil(s.energyNeeds(now: now))
            XCTAssertEqual(NutritionGoals.satFatMax(s, now: now),
                           s.energyNeeds(now: now).map { ($0.goal * 0.10 / 9).rounded() })
        }
    }

    func testForcedValuesWin() {
        var s = profile(80, 178)
        s.calorieGoalOverride = 2000
        s.fatGoalGrams = 55
        XCTAssertEqual(NutritionGoals.calorieGoal(s, now: now), 2000)
        XCTAssertEqual(NutritionGoals.fatMax(s, now: now), 55)
        XCTAssertEqual(NutritionGoals.satFatMax(s, now: now), (2000 * 0.10 / 9).rounded())
    }

    func testDecodingV98SettingsKeepsValuesAndGivesDefaults() throws {
        let json = #"{"proteinGoal":80,"saltMax":5,"heightCm":175,"weightKg":72,"birthYear":1985,"sex":"male","carbGoal":200}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        XCTAssertEqual(s.proteinGoal, 80)
        XCTAssertEqual(s.saltMax, 5)
        XCTAssertEqual(s.heightCm, 175)
        XCTAssertEqual(s.weightKg, 72)
        XCTAssertEqual(s.birthYear, 1985)
        XCTAssertEqual(s.sex, .male)
        XCTAssertEqual(s.carbGoal, 200)
        XCTAssertEqual(s.fatGoalPercent, 35)
        XCTAssertNil(s.fatGoalGrams)
        XCTAssertEqual(s.satFatPercent, 10)
        XCTAssertEqual(s.fiberGoal, 30)
        XCTAssertEqual(s.timeInRangeGoal, 70)
        XCTAssertEqual(s.timeBelowMax, 4)
        XCTAssertNil(s.calorieGoalOverride)
    }
}
