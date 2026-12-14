import XCTest
@testable import LoopV4Kit

/// État des repas du jour (points 34 et 41).
final class MealDayStatusTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let slots = [MealDayStatus.Slot(name: "Petit-déjeuner", minutes: 6 * 60 + 45),
                         MealDayStatus.Slot(name: "Déjeuner", minutes: 12 * 60 + 26),
                         MealDayStatus.Slot(name: "Dîner", minutes: 19 * 60 + 30)]

    private func date(_ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: hour, minute: minute))!
    }

    private func lines(_ entries: [MealDayStatus.Entry], now: Date) -> [MealDayStatus.Line] {
        MealDayStatus.lines(slots: slots, entries: entries, now: now, timeZone: paris)
    }

    /// Matin à 6:58 : rien de saisi, le petit-déjeuner (6:45) est passé.
    func testNothingEnteredAt0658() {
        let result = lines([], now: date(6, 58))
        XCTAssertEqual(result[0], .init(text: "Petit-déjeuner : aucun repas saisi, aucun bolus", tone: .orange))
        XCTAssertEqual(result[1], .init(text: "Déjeuner : aucun repas saisi, aucun bolus", tone: .gray))
        XCTAssertEqual(MealDayStatus.summary(entries: []), "Repas saisis : aucun")
    }

    func testBeforeTheHourIsGray() {
        XCTAssertEqual(lines([], now: date(6, 0))[0].tone, .gray)
    }

    func testConfirmedBolus() {
        let entry = MealDayStatus.Entry(date: date(6, 37), units: 6, grams: 40, delivery: .confirmed)
        XCTAssertEqual(lines([entry], now: date(7, 0))[0],
                       .init(text: "Petit-déjeuner : bolus délivré, 6 U à 6:37", tone: .green))
    }

    func testSentButNotConfirmed() {
        let entry = MealDayStatus.Entry(date: date(6, 37), units: 6, grams: 40, delivery: .sentUnconfirmed)
        XCTAssertEqual(lines([entry], now: date(7, 0))[0],
                       .init(text: "Petit-déjeuner : bolus envoyé à 6:37, pompe pas encore confirmée", tone: .orange))
    }

    func testPenOrPdm() {
        let entry = MealDayStatus.Entry(date: date(6, 37), units: 6, grams: 40, delivery: .pen)
        XCTAssertEqual(lines([entry], now: date(7, 0))[0].text, "Petit-déjeuner : 6 U notés à 6:37 (stylo / PDM)")
    }

    func testMealWithoutInsulin() {
        let entry = MealDayStatus.Entry(date: date(6, 37), units: 0, grams: 40, delivery: .none)
        XCTAssertEqual(lines([entry], now: date(7, 0))[0].text, "Petit-déjeuner : repas saisi à 6:37, aucun bolus")
    }

    /// Un repas saisi à 12:40 compte pour le déjeuner, pas pour le petit-déjeuner.
    func testEntryGoesToItsOwnMeal() {
        let entry = MealDayStatus.Entry(date: date(12, 40), units: 5.5, grams: 60, delivery: .confirmed)
        let result = lines([entry], now: date(13, 0))
        XCTAssertEqual(result[0].tone, .orange)
        XCTAssertEqual(result[1].text, "Déjeuner : bolus délivré, 5,5 U à 12:40")
    }

    func testSummary() {
        let entries = [MealDayStatus.Entry(date: date(6, 37), units: 6, grams: 34, delivery: .confirmed),
                       MealDayStatus.Entry(date: date(12, 40), units: 5, grams: 40, delivery: .confirmed)]
        XCTAssertEqual(MealDayStatus.summary(entries: entries), "2 repas, 74 g")
        XCTAssertEqual(MealDayStatus.summary(entries: [entries[0]]), "1 repas, 34 g")
    }
}
