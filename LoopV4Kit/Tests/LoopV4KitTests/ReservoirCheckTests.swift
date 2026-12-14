import XCTest
@testable import LoopV4Kit

/// Bilan du réservoir. Le 06/12/2026, un bolus de 6,9 U a été compté 13,8 U par Loop ; le réservoir est passé de
/// 212,9 à 206 U : la pompe n'avait délivré que 6,9 U.
final class ReservoirCheckTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 818_236_106)

    private func reading(_ minutes: Double, _ units: Double) -> ReservoirCheck.Reading {
        .init(date: t0.addingTimeInterval(minutes * 60), units: units)
    }

    /// Insuline comptée en une dose, à la minute 1 (dans la première paire de lectures).
    private func counted(_ units: Double, at minutes: Double = 1) -> [ReservoirCheck.Dose] {
        [.init(date: t0.addingTimeInterval(minutes * 60), units: units)]
    }

    /// Bolus démarré à la minute 2 et fini à la minute 5 ; basale comptée nulle par défaut.
    private func bolus(_ counted: Double, basal: Double = 0, before: ReservoirCheck.Reading,
                       after: ReservoirCheck.Reading) -> ReservoirCheck.Discrepancy? {
        ReservoirCheck.afterBolus(counted: counted, basalUnits: basal, bolusStart: t0.addingTimeInterval(120),
                                  bolusEnd: t0.addingTimeInterval(300), before: before, after: after)
    }

    func testBolusCountedTwiceIsADiscrepancy() throws {
        let found = try XCTUnwrap(bolus(13.8, before: reading(0, 212.9), after: reading(10, 206)))
        XCTAssertEqual(found.counted, 13.8, accuracy: 0.0001)
        XCTAssertEqual(found.delivered, 6.9, accuracy: 0.0001)
        XCTAssertEqual(found.text, "Loop compte 13,8 U, la pompe a délivré 6,9 U.")
    }

    func testBolusCountedCorrectlyIsNil() {
        XCTAssertNil(bolus(6.9, before: reading(0, 212.9), after: reading(10, 206)))
    }

    func testBolusGapUnderThresholdIsNil() {
        XCTAssertNil(bolus(7.8, before: reading(0, 212.9), after: reading(10, 206)))
        XCTAssertNotNil(bolus(8.0, before: reading(0, 212.9), after: reading(10, 206)))
    }

    func testBolusPumpDeliveredMoreThanCountedIsAlsoADiscrepancy() {
        XCTAssertNotNil(bolus(3.0, before: reading(0, 212.9), after: reading(10, 206)))
    }

    /// Hausse (nouveau patch), dates inversées, valeurs absurdes : aucune conclusion.
    func testBolusIncoherentReadingsAreNil() {
        XCTAssertNil(bolus(13.8, before: reading(0, 100), after: reading(10, 200)))
        XCTAssertNil(bolus(13.8, before: reading(10, 212.9), after: reading(0, 206)))
        XCTAssertNil(bolus(13.8, before: reading(0, .nan), after: reading(10, 206)))
        XCTAssertNil(bolus(.infinity, before: reading(0, 212.9), after: reading(10, 206)))
        XCTAssertNil(bolus(13.8, before: reading(0, -1), after: reading(10, 206)))
    }

    func testDayWithoutPatchChange() throws {
        let readings = [reading(0, 200), reading(60, 190), reading(120, 180)]
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: counted(25), patchChanges: []))
        XCTAssertEqual(found.delivered, 20, accuracy: 0.0001)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: counted(21.5), patchChanges: []))
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: counted(20), patchChanges: []))
    }

    /// Changement de patch déclaré : le saut de 20 à 200 U et l'amorçage ne sont pas de l'insuline délivrée.
    func testDaySplitByDeclaredPatchChange() throws {
        let readings = [reading(0, 100), reading(60, 90), reading(180, 200), reading(240, 195)]
        let changes = [t0.addingTimeInterval(120 * 60)]
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: counted(15), patchChanges: changes))
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: counted(20), patchChanges: changes))
        XCTAssertEqual(found.delivered, 15, accuracy: 0.0001)
    }

    /// Changement non déclaré : la hausse du réservoir coupe le calcul, sans somme à cheval.
    func testDaySplitByRiseWithoutDeclaredChange() throws {
        let readings = [reading(0, 100), reading(60, 90), reading(120, 200), reading(180, 195)]
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: counted(15), patchChanges: []))
        XCTAssertNotNil(ReservoirCheck.day(readings: readings, counted: counted(20), patchChanges: []))
    }

    /// Changement déclaré entre deux lectures : la paire à cheval est exclue même si le réservoir a baissé.
    func testDayPairAcrossDeclaredChangeIsExcluded() throws {
        let readings = [reading(0, 100), reading(60, 90), reading(120, 50), reading(180, 45)]
        let changes = [t0.addingTimeInterval(90 * 60)]
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: counted(20), patchChanges: changes))
        XCTAssertEqual(found.delivered, 15, accuracy: 0.0001)
    }

    /// Doses comptées pendant la période exclue (changement de patch, amorçage) : jamais de fausse alerte.
    func testDayDosesInExcludedPeriodAreIgnored() throws {
        let readings = [reading(0, 100), reading(60, 90), reading(180, 200), reading(240, 195)]
        let changes = [t0.addingTimeInterval(120 * 60)]
        let doses = counted(10, at: 30) + counted(40, at: 100) + counted(5, at: 200)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: doses, patchChanges: changes))
        // Sans le tri par période, 55 U comptées contre 15 délivrées feraient une fausse alerte.
    }

    /// Une dose en trop dans une période retenue déclenche bien l'alerte.
    func testDayExtraDoseInKeptPeriodAlerts() throws {
        let readings = [reading(0, 100), reading(60, 90), reading(180, 200), reading(240, 195)]
        let changes = [t0.addingTimeInterval(120 * 60)]
        let doses = counted(10, at: 30) + counted(40, at: 100) + counted(10, at: 200)
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: doses, patchChanges: changes))
        XCTAssertEqual(found.counted, 20, accuracy: 0.0001)
        XCTAssertEqual(found.delivered, 15, accuracy: 0.0001)
    }

    func testDayReadingsOutOfOrderAreSorted() {
        let readings = [reading(120, 180), reading(0, 200), reading(60, 190)]
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: counted(20), patchChanges: []))
    }

    func testDayMissingOrIncoherentReadingsAreNil() {
        XCTAssertNil(ReservoirCheck.day(readings: [], counted: counted(30), patchChanges: []))
        XCTAssertNil(ReservoirCheck.day(readings: [reading(0, 200)], counted: counted(30), patchChanges: []))
        XCTAssertNil(ReservoirCheck.day(readings: [reading(0, 200), reading(60, .nan)], counted: counted(30), patchChanges: []))
        XCTAssertNil(ReservoirCheck.day(readings: [reading(0, 200), reading(60, 190)], counted: counted(-1), patchChanges: []))
        // Aucune paire exploitable (réservoir qui ne fait que monter) : nil.
        XCTAssertNil(ReservoirCheck.day(readings: [reading(0, 100), reading(60, 200)], counted: counted(30), patchChanges: []))
        // Deux lectures au même instant : rien à comparer.
        XCTAssertNil(ReservoirCheck.day(readings: [reading(0, 200), reading(0, 190)], counted: counted(30), patchChanges: []))
    }

    func testBolusBasalIsAddedToCounted() {
        // 6,9 U de bolus + 0,5 U de basale comptés, 7,4 U partis : pas d'alerte.
        XCTAssertNil(bolus(6.9, basal: 0.5, before: reading(0, 212.9), after: reading(10, 205.5)))
    }

    func testBolusLongWindowOrBadAnchorsAreNil() {
        // Basale de 3 h entre les lectures : nil.
        XCTAssertNil(bolus(13.8, basal: 3, before: reading(0, 212.9), after: reading(180, 206)))
        // Lecture d'avant plus de 15 min avant le bolus.
        XCTAssertNil(ReservoirCheck.afterBolus(counted: 13.8, basalUnits: 0, bolusStart: t0.addingTimeInterval(20 * 60),
                                               bolusEnd: t0.addingTimeInterval(25 * 60),
                                               before: reading(0, 212.9), after: reading(30, 206)))
        // Bolus encore en cours à la lecture d'après.
        XCTAssertNil(bolus(13.8, before: reading(0, 212.9), after: reading(4, 206)))
        // Baisse de 40 U : changement de patch, pas un bolus.
        XCTAssertNil(bolus(13.8, before: reading(0, 246), after: reading(10, 206)))
    }

    /// Seuil exact : 7,9 compté contre 6,9 délivré fait 1 U pile, pas d'alerte.
    func testBolusExactThresholdIsNil() {
        XCTAssertNil(bolus(7.9, before: reading(0, 212.9), after: reading(10, 206)))
    }

    func testDayExactThresholdIsNil() {
        let readings = [reading(0, 200), reading(60, 190)]
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: counted(12), patchChanges: []))
        XCTAssertNotNil(ReservoirCheck.day(readings: readings, counted: counted(12.1), patchChanges: []))
    }

    /// Baisse de 40 U entre deux lectures : changement de patch non déclaré vers un réservoir plus bas, paire exclue.
    func testDayBigDropIsTreatedAsPatchChange() throws {
        let readings = [reading(0, 300), reading(60, 290), reading(120, 250), reading(180, 245)]
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: counted(15) + counted(5, at: 150), patchChanges: []))
        XCTAssertEqual(found.delivered, 15, accuracy: 0.0001)
        XCTAssertEqual(found.counted, 20, accuracy: 0.0001)
    }

    /// Dose pile sur la borne de fin d'une paire : comptée dans cette paire, une seule fois.
    func testDayDoseOnBoundaryCountedOnce() throws {
        let readings = [reading(0, 200), reading(60, 190), reading(120, 180)]
        let doses = counted(10, at: 60) + counted(10, at: 120)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: doses, patchChanges: []))
        XCTAssertNotNil(ReservoirCheck.day(readings: readings, counted: doses + counted(3, at: 60), patchChanges: []))
    }

    /// Bolus en cours à la dernière lecture : la dernière paire est exclue en entier (délivré et compté).
    func testDayBolusInProgressAtLastReadingExcludesPair() throws {
        let readings = [reading(0, 200), reading(60, 190), reading(120, 188)]
        // 6,9 U comptées à la minute 115 mais 2 U seulement parties à la lecture de 120 : sans exclusion, fausse alerte.
        let doses = counted(10, at: 30) + counted(6.9, at: 115)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: doses, patchChanges: []))
        // Dose tardive dans une paire suivie d'une paire retenue : aucune exclusion, le compté et le délivré se suivent.
        let more = readings + [reading(180, 180)]
        let found = ReservoirCheck.day(readings: more, counted: doses, patchChanges: [])
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.delivered ?? 0, 20, accuracy: 0.0001)
    }

    /// Bolus en cours à une borne suivie d'un changement de patch : paire exclue.
    func testDayBolusInProgressBeforePatchChangeExcludesPair() {
        let readings = [reading(0, 200), reading(60, 190), reading(120, 188), reading(180, 300), reading(240, 295)]
        let doses = counted(10, at: 30) + counted(6.9, at: 115) + counted(5, at: 200)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: doses,
                                        patchChanges: [t0.addingTimeInterval(150 * 60)]))
    }

    /// Bolus en cours à la première lecture : la fin de la livraison est dans le délivré, la dose est datée avant.
    func testDayBolusInProgressAtFirstReadingExcludesPair() {
        let readings = [reading(0, 200), reading(60, 195), reading(120, 190)]
        // 6,9 U comptées à la minute -5, 2 U seulement parties avant la lecture de 0 : le reste (4,9) tombe dans la paire.
        let doses = counted(6.9, at: -5) + counted(5, at: 90)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: doses, patchChanges: []))
        // Même chose après une paire exclue (changement de patch déclaré).
        let after = [reading(0, 100), reading(60, 300), reading(120, 295), reading(180, 290)]
        let doses2 = counted(6.9, at: 55) + counted(5, at: 150)
        XCTAssertNil(ReservoirCheck.day(readings: after, counted: doses2,
                                        patchChanges: [t0.addingTimeInterval(30 * 60)]))
        // Une dose ancienne (plus de 15 min avant) n'exclut rien : l'alerte reste possible.
        let old = counted(6.9, at: -30) + counted(20, at: 90)
        XCTAssertNotNil(ReservoirCheck.day(readings: readings, counted: old, patchChanges: []))
    }

    /// Journée sans changement de patch mais avec un trou de lectures : reste juste (paire longue retenue).
    func testDayWithReadingGapStaysCorrect() throws {
        let readings = [reading(0, 200), reading(60, 195), reading(600, 170), reading(660, 165)]
        let doses = counted(5, at: 30) + counted(25, at: 300) + counted(5, at: 630)
        XCTAssertNil(ReservoirCheck.day(readings: readings, counted: doses, patchChanges: []))
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: doses + counted(4, at: 400), patchChanges: []))
        XCTAssertEqual(found.delivered, 35, accuracy: 0.0001)
    }

    /// Lectures à la même date : la plus basse est gardée.
    func testDayDuplicateDatesKeepLowest() throws {
        let readings = [reading(0, 200), reading(60, 195), reading(60, 190)]
        let found = try XCTUnwrap(ReservoirCheck.day(readings: readings, counted: counted(15), patchChanges: []))
        XCTAssertEqual(found.delivered, 10, accuracy: 0.0001)
    }

    func testThresholds() {
        XCTAssertEqual(ReservoirCheck.bolusThreshold, 1.0)
        XCTAssertEqual(ReservoirCheck.dayThreshold, 2.0)
    }
}
