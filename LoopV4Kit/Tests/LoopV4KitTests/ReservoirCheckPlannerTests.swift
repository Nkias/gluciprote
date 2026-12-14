import XCTest
@testable import LoopV4Kit

/// Choix des lectures, regroupement des bolus et mémoire des contrôles (R4). Cas réel du 06/12/2026 : bolus de
/// 6,9 U compté 13,8 U, réservoir 212,9 -> 206 U.
final class ReservoirCheckPlannerTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 818_236_106)

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private func reading(_ minutes: Double, _ units: Double) -> ReservoirCheck.Reading { .init(date: at(minutes), units: units) }
    private func bolus(_ start: Double, _ end: Double, _ units: Double, declared: Bool = false) -> ReservoirCheckPlanner.Bolus {
        .init(start: at(start), end: at(end), units: units, declared: declared)
    }
    /// Basale à 0 sur toute la journée : le contrôle ne dépend que des bolus.
    private var noBasal: [ReservoirCheckPlanner.BasalSegment] { [.init(start: at(-600), end: at(600), unitsPerHour: 0)] }

    private func plans(_ boluses: [ReservoirCheckPlanner.Bolus], readings: [ReservoirCheck.Reading],
                       basal: [ReservoirCheckPlanner.BasalSegment]? = nil, settled: [DateInterval] = [],
                       now: Double) -> [ReservoirCheckPlanner.Plan] {
        ReservoirCheckPlanner.plans(boluses: boluses, basal: basal ?? noBasal,
                                    readings: readings.map { .init(date: $0.date, units: $0.units) }, settled: settled,
                                    now: at(now))
    }

    func testDoubleCountedBolusIsReported() throws {
        // Bolus de 13,8 U compté (6,9 U réels) : début à 2, fin à 5, lecture d'après à 20.
        let found = plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(20, 206)], now: 21)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].key, ReservoirCheckPlanner.key(start: at(2)))
        XCTAssertEqual(found[0].discrepancy?.text, "Loop compte 13,8 U, la pompe a délivré 6,9 U.")
    }

    func testCorrectBolusIsSettledWithoutDiscrepancy() {
        let found = plans([bolus(2, 5, 6.9)], readings: [reading(0, 212.9), reading(20, 206)], now: 21)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].discrepancy)
    }

    func testNothingBeforeFifteenMinutesAfterEnd() {
        XCTAssertTrue(plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(18, 206)], now: 19).isEmpty)
    }

    func testWaitsForAfterReadingThenAbandonsAfterSixtyMinutes() {
        let readings = [reading(0, 212.9)]
        XCTAssertTrue(plans([bolus(2, 5, 13.8)], readings: readings, now: 30).isEmpty)
        let abandoned = plans([bolus(2, 5, 13.8)], readings: readings, now: 61)
        XCTAssertEqual(abandoned.count, 1)
        XCTAssertNil(abandoned[0].discrepancy)
    }

    func testAfterReadingBeforeDueIsNotUsed() {
        // Lecture à 10 (avant 5 + 15) ignorée : on attend celle de 25.
        let early = plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(10, 206)], now: 22)
        XCTAssertTrue(early.isEmpty)
        let late = plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(10, 208), reading(25, 206)], now: 26)
        XCTAssertNotNil(late.first?.discrepancy)
    }

    func testNoBeforeReadingAbandons() {
        // Lecture d'avant 30 min avant le bolus : trop vieille, aucune autre ne viendra.
        let found = plans([bolus(30, 33, 13.8)], readings: [reading(0, 212.9), reading(50, 206)], now: 50)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].discrepancy)
    }

    func testReadingAfterBolusStartIsNotABeforeReading() {
        let found = plans([bolus(2, 5, 13.8)], readings: [reading(3, 210), reading(20, 206)], now: 21)
        XCTAssertNil(found.first?.discrepancy)
        XCTAssertEqual(found.count, 1)
    }

    func testCloseBolusesFormOneCheck() throws {
        // Deux bolus de 6,9 U à 10 min d'écart, 13,8 U comptés, 6,9 U délivrés : une seule alerte.
        let boluses = [bolus(2, 4, 6.9), bolus(14, 16, 6.9)]
        let found = plans(boluses, readings: [reading(0, 212.9), reading(32, 206)], now: 33)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].key, ReservoirCheckPlanner.key(start: at(2)))
        let discrepancy = try XCTUnwrap(found[0].discrepancy)
        XCTAssertEqual(discrepancy.counted, 13.8, accuracy: 0.0001)
    }

    func testSecondBolusDuringWaitMovesTheDueDate() {
        // Le premier serait dû à 19 min ; le second (début 14) repousse l'échéance à 16 + 15 = 31.
        let boluses = [bolus(2, 4, 3), bolus(14, 16, 3)]
        XCTAssertTrue(plans(boluses, readings: [reading(0, 212.9), reading(25, 206)], now: 26).isEmpty)
    }

    func testFarApartBolusesAreSeparateChecks() {
        let boluses = [bolus(2, 4, 3), bolus(60, 62, 3)]
        let readings = [reading(0, 212), reading(20, 209), reading(58, 209), reading(80, 206)]
        let found = plans(boluses, readings: readings, now: 81)
        XCTAssertEqual(found.count, 2)
        XCTAssertNil(found[0].discrepancy)
        XCTAssertNil(found[1].discrepancy)
    }

    func testBolusStartingInsideWindowButOutsideGroupAbandons() {
        // Second bolus de la pompe commencé à 30 (plus de 15 min après la fin du premier), donc hors groupe.
        // Avec la lecture d'après de 21, il est hors fenêtre : l'écart est signalé. Sans elle, la lecture d'après
        // est celle de 40 : le second bolus est dans la fenêtre sans faire partie du groupe, rien à conclure.
        let boluses = [bolus(2, 4, 13.8), bolus(30, 31, 1)]
        let found = plans(boluses, readings: [reading(0, 212.9), reading(21, 206), reading(40, 205)], now: 41)
        XCTAssertEqual(found.first?.key, ReservoirCheckPlanner.key(start: at(2)))
        XCTAssertNotNil(found.first?.discrepancy)
        let late = plans(boluses, readings: [reading(0, 212.9), reading(40, 205)], now: 41)
        XCTAssertNotNil(late.first)
        XCTAssertNil(late.first?.discrepancy)
    }

    func testSettledKeyIsNeverPlannedAgain() {
        let settled = [DateInterval(start: at(2), end: at(5))]
        XCTAssertTrue(plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(20, 206)], settled: settled, now: 21).isEmpty)
    }

    func testShiftedStartOfSameGroupIsStillSettled() {
        // Début recalé de 30 s à la réconciliation, ou premier bolus sorti de la fenêtre : même groupe, une seule alerte.
        let readings = [reading(0, 212.9), reading(20, 206)]
        let first = plans([bolus(2, 5, 13.8)], readings: readings, now: 21)
        XCTAssertNotNil(first.first?.discrepancy)
        let settled = first.map { DateInterval(start: $0.start, end: $0.end) }
        let shifted = ReservoirCheckPlanner.Bolus(start: at(2.5), end: at(5), units: 13.8)
        XCTAssertTrue(plans([shifted], readings: readings, settled: settled, now: 22).isEmpty)
        XCTAssertTrue(plans([bolus(4, 5, 13.8)], readings: readings, settled: settled, now: 22).isEmpty)
    }

    func testAbandonCarriesAReason() {
        let found = plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9)], now: 61)
        XCTAssertNotNil(found.first?.note)
        XCTAssertNil(plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(20, 206)], now: 21).first?.note)
    }

    func testLongChainOfBolusesIsAbandoned() {
        // Micro-bolus toutes les 5 min pendant 50 min : au-delà de 45 min, abandon (documenté).
        let chain = stride(from: 2.0, through: 52.0, by: 5.0).map { bolus($0, $0 + 1, 0.5) }
        let found = plans(chain, readings: [reading(0, 212.9), reading(80, 200)], now: 81)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].discrepancy)
        XCTAssertEqual(found[0].note, "chaîne de bolus de plus de 45 min")
    }

    func testDeclaredDoseDatedInWindowCountsAndRaisesAlert() throws {
        // Bolus de la pompe 6,9 U (2 à 5) + dose déclarée de 6,9 U datée à 22, lecture d'après à 25 : réservoir -6,9.
        let boluses = [bolus(2, 5, 6.9), bolus(22, 22, 6.9, declared: true)]
        let found = plans(boluses, readings: [reading(0, 212.9), reading(25, 206)], now: 26)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].note)
        XCTAssertEqual(try XCTUnwrap(found[0].discrepancy).counted, 13.8, accuracy: 0.0001)
    }

    func testBasalIsCountedWithTheBolus() {
        // Basale 1,2 U/h pendant 20 min = 0,4 U : 6,5 U de bolus + 0,4 U = 6,9 U, pas d'écart.
        let basal = [ReservoirCheckPlanner.BasalSegment(start: at(-60), end: at(60), unitsPerHour: 1.2)]
        let found = plans([bolus(2, 5, 6.5)], readings: [reading(0, 212.9), reading(20, 206)], basal: basal, now: 21)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].discrepancy)
    }

    func testBasalMissingAbandons() {
        let found = plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(20, 206)], basal: [], now: 21)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].discrepancy)
    }

    func testOverlappingBasalSegmentsAreNotCountedTwice() throws {
        let segments = [ReservoirCheckPlanner.BasalSegment(start: at(0), end: at(60), unitsPerHour: 1),
                        .init(start: at(10), end: at(30), unitsPerHour: 1)]
        let units = try XCTUnwrap(ReservoirCheckPlanner.basalUnits(segments, from: at(0), to: at(30)))
        XCTAssertEqual(units, 0.5, accuracy: 0.0001)
    }

    func testRisingReservoirIsPatchChange() {
        let found = plans([bolus(2, 5, 13.8)], readings: [reading(0, 20), reading(20, 200)], now: 21)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].discrepancy)
    }

    func testDeclaredDoubleIsCountedInTheTotal() throws {
        // Bolus de la pompe 6,9 U + dose déclarée 6,9 U : les deux sont des bolus de Loop, donc comptés (doublon).
        let found = plans([bolus(2, 5, 6.9), bolus(3, 3, 6.9, declared: true)], readings: [reading(0, 212.9), reading(20, 206)], now: 21)
        XCTAssertEqual(try XCTUnwrap(found.first?.discrepancy).counted, 13.8, accuracy: 0.0001)
    }

    func testStoreRecordsOnlyValueChanges() {
        let suite = "reservoir-check-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReservoirCheckStore(defaults: defaults)
        store.observe(units: 212.9, at: at(0), now: at(1))
        store.observe(units: 212.9, at: at(5), now: at(5))    // même valeur : seule la confirmation avance
        store.observe(units: 212.9, at: at(10), now: at(10))
        store.observe(units: 210, at: at(15), now: at(15))    // valeur nouvelle, datée de la boucle qui la voit
        XCTAssertEqual(store.readings.map(\.units), [212.9, 210])
        XCTAssertEqual(store.readings[0].date, at(0))
        XCTAssertEqual(store.readings[0].confirmedUntil, at(10))
        store.observe(units: 205, at: at(1000), now: at(15))  // dans le futur : refusée
        XCTAssertEqual(store.readings.count, 2)
        store.observe(units: 211, at: at(7), now: at(16))     // plus ancienne que la dernière : ignorée
        XCTAssertEqual(store.readings.count, 2)
        store.settle(start: at(10), end: at(12), now: at(15))
        XCTAssertEqual(ReservoirCheckStore(defaults: defaults).settled, [DateInterval(start: at(10), end: at(12))])
        store.settle(start: at(100), end: at(102), now: at(110))
        XCTAssertEqual(ReservoirCheckStore(defaults: defaults).settled.count, 2)
        store.settle(start: at(8 * 24 * 60), end: at(8 * 24 * 60 + 2), now: at(8 * 24 * 60 + 10))   // 8 jours plus tard
        XCTAssertEqual(ReservoirCheckStore(defaults: defaults).settled.count, 1)
    }

    func testUnchangedValueIsNotAnAfterReading() {
        // Valeur toujours 212,9 à 20 : pas de lecture nouvelle, on attend ; à 61 min, abandon tracé.
        let readings = [reading(0, 212.9), reading(20, 212.9)]
        XCTAssertTrue(plans([bolus(2, 5, 13.8)], readings: readings, now: 30).isEmpty)
        XCTAssertNotNil(plans([bolus(2, 5, 13.8)], readings: readings, now: 61).first?.note)
    }

    func testAfterReadingMustDifferFromValueAtEndOfBolus() {
        // Valeur changée à 8 (après la fin, avant l'échéance) : la lecture d'après est la première valeur nouvelle
        // par rapport à celle de la fin (212,9) observée à partir de 19 min, ici 22 (205).
        let found = plans([bolus(2, 5, 13.8)], readings: [reading(0, 212.9), reading(8, 208), reading(22, 205)], now: 23)
        XCTAssertEqual(found.first?.discrepancy?.delivered ?? 0, 7.9, accuracy: 0.0001)
    }

    func testBeforeValueHeldSinceLongIsValidWhenConfirmed() {
        // Valeur vue à 0 et confirmée jusqu'à 25 : le bolus à 30 a bien une lecture d'avant (comptée à 25).
        let observed = [ReservoirCheckPlanner.Observation(date: at(0), units: 212.9, confirmedUntil: at(25)),
                        .init(date: at(50), units: 206)]
        let found = ReservoirCheckPlanner.plans(boluses: [bolus(30, 33, 13.8)], basal: noBasal, readings: observed,
                                                settled: [], now: at(51))
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found[0].note)
        XCTAssertNotNil(found[0].discrepancy)
        // Même valeur, jamais confirmée après 0 : lecture trop ancienne, abandon.
        let stale = [ReservoirCheckPlanner.Observation(date: at(0), units: 212.9), .init(date: at(50), units: 206)]
        XCTAssertNotNil(ReservoirCheckPlanner.plans(boluses: [bolus(30, 33, 13.8)], basal: noBasal, readings: stale,
                                                    settled: [], now: at(51)).first?.note)
    }

    func testCheckKindHasSummaryAndNoDelivery() {
        let action = LoopAction(date: t0, kind: .reservoirDiscrepancy, mode: nil, simulated: false,
                                reason: "Loop compte 13,8 U, la pompe a délivré 6,9 U. Vérifie l'insuline active dans l'onglet Log.")
        XCTAssertEqual(action.summary, "Écart entre Loop et le réservoir de la pompe")
        XCTAssertTrue(action.body().contains("Vérifie l'insuline active dans l'onglet Log."))
        XCTAssertFalse(action.body().contains("Rien n'a été envoyé"))
    }
}
