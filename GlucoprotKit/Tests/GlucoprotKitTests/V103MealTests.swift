import XCTest
@testable import GlucoprotKit

/// Écran Repas de la V103 : insuline active inconnue, dose de la boucle fermée hors de l'écran, rappel du brouillon.
final class V103MealTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var settings: Settings {
        var settings = Settings()
        settings.maxBolus = nil
        return settings
    }

    func testUnknownInsulinNeverProposesADose() {
        let known = BolusCalculator.compute(carbs: 60, glucose: 150, settings: settings, at: now, insulinOnBoard: 0)
        let unknown = BolusCalculator.compute(carbs: 60, glucose: 150, settings: settings, at: now, insulinOnBoard: 0, insulinUnknown: true)
        XCTAssertGreaterThan(known.total, 0)
        XCTAssertEqual(unknown.total, 0)
        XCTAssertTrue(unknown.isInsulinUnknown)
    }

    /// D1 : avec une pompe, l'estimation d'après les repas ne remplace pas une valeur que Loop n'a pas.
    func testPumpWithoutLoopValueIsUnknown() {
        let estimate = ActiveInsulinReading(value: 1.5, fromLoop: nil)
        XCTAssertNil(estimate.forDose(usesPump: true))
        XCTAssertEqual(estimate.forDose(usesPump: false), 1.5)
        XCTAssertEqual(ActiveInsulinReading(value: 0, fromLoop: 0).forDose(usesPump: true), 0)
    }

    private func action(_ iob: Double?, episode: [Double] = [], active: Bool = true, sent: Double? = 2) -> EnteredMealPolicy.Action {
        EnteredMealPolicy.closedLoopAction(carbs: 60, episodeCarbs: episode, glucose: 150, settings: settings, date: now,
                                           resugar: false, insulinOnBoard: iob, activeEpisode: active, alreadySent: sent)
    }

    func testClosedLoopDoseAddsAllEntriesAndSentUnits() {
        let expected = BolusCalculator.compute(carbs: 90, glucose: 150, settings: settings, at: now, insulinOnBoard: 1).total + 2
        XCTAssertEqual(action(1, episode: [30]), .incorporate(expected))
    }

    func testClosedLoopDoseWithUnknownInsulinAddsNothing() {
        XCTAssertEqual(action(nil), .incorporate(2), "seulement ce qui est déjà parti")
    }

    func testDraftReminderDate() throws {
        let food = try XCTUnwrap(DefaultFoods.all.first)
        let draft = MealDraftSnapshot(savedAt: now, entries: [.init(food: food, quantity: 1, mode: .grams)])
        XCTAssertEqual(MealDraftNotification.date(for: draft, now: now), now.addingTimeInterval(1800))
        XCTAssertNil(MealDraftNotification.date(for: draft, now: now.addingTimeInterval(1801)), "déjà rappelé")
        XCTAssertNil(MealDraftNotification.date(for: MealDraftSnapshot(savedAt: now, entries: []), now: now))
        XCTAssertTrue(MealDraftNotification.text(count: 1).hasPrefix("1 aliment en"))
    }
}
