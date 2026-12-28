import XCTest
@testable import LoopV4Kit

/// (V104) « Plus » et « Moins » sur les glucides. Valeurs fictives.
final class PlusMinusCarbsTests: XCTestCase {
    private func basis(_ carbs: Double = 50, ratio: Double = 10, correction: Double = 0, deducted: Double = 0,
                       step: Double = 0.05, maxBolus: Double? = nil) -> MealTimeDose.Basis {
        MealTimeDose.Basis(carbs: carbs, carbRatio: ratio, correctionUnits: correction, deductedInsulin: deducted,
                           step: step, maxBolus: maxBolus)!
    }

    private func units(_ b: MealTimeDose.Basis, _ c: MealTimeDose.Choice, maxBolus: Double = 25) -> Double {
        MealTimeDose.scaled(basis: b, choice: c, maxBolus: maxBolus, mode: .semiClosed)!.units
    }

    func testMoreAndLessMultiplyCarbs() {
        let b = basis(correction: 1.4, deducted: 2)
        XCTAssertEqual(units(b, .more), 5.9, accuracy: 0.001)
        XCTAssertEqual(units(b, .less), 2.9, accuracy: 0.001)
        // À ×1 : la dose de l'alerte.
        XCTAssertEqual(b.units(for: nil), 4.4, accuracy: 0.001)
    }

    func testStepOfTheAlertIsKept() {
        // 53 g ÷ 10 = 5,3 U ; au pas de 0,5 U : 5 U à l'alerte, « Plus » 68,9 g = 6,5 U.
        let b = basis(53, step: 0.5)
        XCTAssertEqual(b.units(for: nil), 5, accuracy: 0.001)
        XCTAssertEqual(units(b, .more), 6.5, accuracy: 0.001)
    }

    func testLessCanReachZero() {
        let b = basis(deducted: 4)
        XCTAssertEqual(units(b, .less), 0)
        XCTAssertEqual(units(b, .more), 2.5, accuracy: 0.001)
    }

    func testCeilings() {
        let s = MealTimeDose.scaled(basis: basis(80), choice: .more, maxBolus: 9, mode: .semiClosed)!
        XCTAssertEqual(s.units, 9)
        XCTAssertEqual(s.surplus, 1.4, accuracy: 0.001)
        let big = MealTimeDose.scaled(basis: basis(240), choice: .more, maxBolus: 40, mode: .closed)!
        XCTAssertEqual(big.units, BolusCeiling.limit)
        XCTAssertEqual(big.surplus, 6.2, accuracy: 0.001)
        XCTAssertEqual(units(basis(240), .less, maxBolus: 40), 16.8, accuracy: 0.001)
        // Bolus maximum connu de Gluciprote à l'alerte.
        XCTAssertEqual(units(basis(80, maxBolus: 8), .more), 8)
    }

    func testBasisRefusesUnreadableValuesAndOpenLoop() {
        XCTAssertNil(MealTimeDose.Basis(carbs: 0, carbRatio: 10, correctionUnits: 0, deductedInsulin: 0))
        XCTAssertNil(MealTimeDose.Basis(carbs: 50, carbRatio: 0, correctionUnits: 0, deductedInsulin: 0))
        XCTAssertNil(MealTimeDose.Basis(carbs: 50, carbRatio: 10, correctionUnits: .nan, deductedInsulin: 0))
        XCTAssertNil(MealTimeDose.Basis(carbs: 50, carbRatio: 10, correctionUnits: 0, deductedInsulin: -1))
        XCTAssertNil(MealTimeDose.scaled(basis: basis(), choice: .more, maxBolus: 10, mode: .open))
        XCTAssertNil(MealTimeDose.scaled(basis: basis(), choice: .more, maxBolus: nil, mode: .closed))
    }

    func testChangeText() {
        XCTAssertEqual(MealTimeDose.changeText(choice: .more, usualCarbs: 50), "65 g au lieu de 50 g")
        XCTAssertEqual(MealTimeDose.changeText(choice: .less, usualCarbs: nil), "dose ×0,7 (pas les glucides)")
    }

    private func episode(_ estimated: Double = 5) -> AutoMealEpisode {
        AutoMealEpisode(moment: .lunch, mealTime: Date(timeIntervalSince1970: 0), start: Date(timeIntervalSince1970: 0),
                        estimatedUnits: estimated, baselineGlucose: 150)
    }

    func testNoCumulativePresses() {
        var e = episode()
        e.habitualBasis = basis()
        for choice in [MealTimeDose.Choice.more, .more, .less, .more] {
            let s = e.resized(choice, maxBolus: 25)!
            e.habitualUnits = e.habitualUnits ?? e.estimatedUnits
            e.estimatedUnits = s.units
        }
        XCTAssertEqual(e.estimatedUnits, 6.5, accuracy: 0.001)
    }

    func testWithoutCarbsTheV103CalculationRemains() {
        var e = episode(6)
        e.habitualUnits = 5
        XCTAssertNil(e.usualCarbs)
        XCTAssertEqual(e.resized(.more, maxBolus: 25)?.units ?? 0, 6.5, accuracy: 0.001)
        XCTAssertFalse(e.hasEnteredMeal)
        e.enteredMealID = "fictif"
        XCTAssertTrue(e.hasEnteredMeal)
    }

    /// Fichiers écrits par la V103 : sans `basis`, `habitualBasis` ni `announcedBasis`.
    func testV103FilesStillDecode() throws {
        let habitual = try JSONDecoder().decode(MealTimeDose.Habitual.self, from: Data(#"{"baseUnits":5,"moment":"lunch"}"#.utf8))
        XCTAssertNil(habitual.basis)
        let json = """
        {"id":"00000000-0000-0000-0000-000000000001","moment":"lunch","mealTime":0,"start":0,"estimatedUnits":5,
         "baselineGlucose":150,"sentUnits":2,"parts":1,"riseSeen":false,"habitualUnits":4}
        """
        let read = try JSONDecoder().decode(AutoMealEpisode.self, from: Data(json.utf8))
        XCTAssertNil(read.habitualBasis)
        XCTAssertNil(read.announcedBasis)
        XCTAssertEqual(read.habitualUnits, 4)
        // Aller-retour avec les nouveaux champs.
        var e = episode()
        e.habitualBasis = basis()
        XCTAssertEqual(try JSONDecoder().decode(AutoMealEpisode.self, from: JSONEncoder().encode(e)), e)
    }

    // MARK: - « Je mange »

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(_ type: AnnouncedMealType = .usual, carbs: Double = 60, glucose: Double? = 150, iob: Double = 1,
                      reco: Double? = 100) -> AnnouncedMealPlan {
        AnnouncedMeal.plan(type: type, reference: AnnouncedMealReference(moment: .lunch, carbs: carbs), settings: .default,
                           carbRatio: 10, sensitivity: 40, glucose: glucose, glucoseDate: now, insulinOnBoard: iob,
                           loopRecommendation: reco, now: now, target: 110)
    }

    func testAnnouncedTimesOneIsExactlyTheAnnouncedDose() {
        for type in AnnouncedMealType.allCases {
            for glucose in [80.0, 110, 153] {
                let p = plan(type, carbs: 47, glucose: glucose)
                // Dose nulle : rien à refaire, pas de base.
                XCTAssertEqual(p.basis?.units(for: nil), p.totalUnits > 0 ? p.totalUnits : nil, "\(type) \(glucose)")
            }
        }
    }

    func testAnnouncedMultipliesCarbs() {
        // 60 g ÷ 10 + (150 − 110) ÷ 40 − 1 = 6 U ; « Plus » : 78 g → 7,8 U ; « Moins » : 42 g → 4,2 U.
        let p = plan()
        XCTAssertEqual(p.totalUnits, 6, accuracy: 0.001)
        XCTAssertEqual(p.basis?.scaled(choice: .more, maxBolus: 25)?.units ?? 0, 7.8, accuracy: 0.001)
        XCTAssertEqual(p.basis?.scaled(choice: .less, maxBolus: 25)?.units ?? 0, 4.2, accuracy: 0.001)
    }

    func testAnnouncedCappedByLoopRecommendationHasNoBasis() {
        XCTAssertNil(plan(reco: 3).basis)
        XCTAssertEqual(plan(reco: 3).totalUnits, 3)
        XCTAssertNil(plan(reco: nil).basis)
        XCTAssertNotNil(plan(reco: 6).basis)
    }

    func testTakeOverKeepsTheBasisAndDeductsManualBolus() {
        let p = plan()
        guard case .start(let e, _) = AnnouncedMeal.takeOver(
            existing: nil, type: .usual, plan: p, sentFirst: 2, carbsSaved: true, firstDoseKnown: true, recentUserBolus: 1.5,
            glucose: 150, mode: .closed, pumpPiloted: true, senderReady: true, carbEntryID: UUID(),
            now: now, timeZone: TimeZone(secondsFromGMT: 0)!) else { return XCTFail("départ attendu") }
        XCTAssertEqual(e.announcedBasis?.units(for: nil), e.estimatedUnits)
        XCTAssertEqual(e.usualCarbs, 60)
        XCTAssertEqual(e.resized(.more, maxBolus: 25)?.units ?? 0, 6.3, accuracy: 0.001)
    }

    /// Tableau « avant / après » pour cinq cas fictifs : 50 g habituels, ratio 10 g/U, sensibilité 50, cible 110.
    func testBeforeAfterTable() {
        let cases: [(glucose: Double, iob: Double)] = [(110, 0), (180, 0), (95, 0), (110, 2), (110, 4)]
        print("TABLEAU | glycémie | insuline active | habituelle | Moins avant | Moins après | Plus avant | Plus après |")
        for c in cases {
            let b = basis(correction: (c.glucose - 110) / 50, deducted: c.iob)
            let usual = b.units(for: nil)
            func before(_ choice: MealTimeDose.Choice) -> Double {
                MealTimeDose.scaled(base: usual, choice: choice, maxBolus: 25, mode: .semiClosed)!.units
            }
            print(String(format: "TABLEAU | %.0f | %.0f U | %.2f | %.2f | %.2f | %.2f | %.2f |", c.glucose, c.iob, usual,
                         before(.less), units(b, .less), before(.more), units(b, .more)))
        }
    }
}
