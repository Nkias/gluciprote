import XCTest
@testable import LoopV4Kit

/// V106 lot D : ligne « couverts, actifs, écart », prévision à 1 h, 2 h et 4 h et verdict de réajustement.
/// Valeurs fictives, ratio 6 g/U, cible 70 à 180 mg/dL.
final class CoverageReadingTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Paris")!
    /// Mercredi 10 juin 2026 à 14 h 00 (Paris).
    private lazy var afternoon = date(14, 0)

    private func date(_ hour: Int, _ minute: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: hour, minute: minute))!
    }

    /// Prévision plate à 150 mg/dL, un point toutes les 5 min sur `minutes`, sauf aux minutes de `values`.
    private func curve(from start: Date, minutes: Int = 240, _ values: [Int: Double] = [:]) -> [CoverageInput.Point] {
        stride(from: 5, through: minutes, by: 5).map {
            CoverageInput.Point(date: start.addingTimeInterval(Double($0) * 60), mgdl: values[$0] ?? 150)
        }
    }

    private func input(now: Date? = nil, glucose: Double? = 150, age: TimeInterval = 60, iob: Double? = 2,
                       cob: Double? = 42, ratio: Double? = 6, at2h: Double = 220, loopAge: TimeInterval? = 60,
                       errors: [Int: Double] = [:], planned: Bool = false, recommendation: Double? = 20,
                       forecast: [CoverageInput.Point]? = nil) -> CoverageInput {
        let now = now ?? afternoon
        return CoverageInput(now: now, timeZone: zone, glucose: glucose, glucoseDate: now.addingTimeInterval(-age),
                             insulinOnBoard: iob, carbsOnBoard: cob, carbRatio: ratio,
                             lastLoop: loopAge.map { now.addingTimeInterval(-$0) },
                             forecast: forecast ?? curve(from: now, [120: at2h]), measuredErrors: errors,
                             rangeLow: 70, rangeHigh: 180, insulinPlanned: planned, loopRecommendation: recommendation)
    }

    private func reading(_ input: CoverageInput, file: StaticString = #filePath, line: UInt = #line) -> CoverageReading? {
        guard case .reading(let r) = CoverageReading.make(input) else {
            XCTFail("indisponible", file: file, line: line)
            return nil
        }
        return r
    }

    private func texts(_ input: CoverageInput) -> CoverageTexts { CoverageTexts.make(CoverageReading.make(input)) }

    // MARK: Ligne « couverts, actifs, écart »

    func testCoveredActiveAndGap() throws {
        // Couverts : 2 U × 6 g/U = 12 g ; actifs : 42 g ; écart : 30 g, soit 5 U.
        let r = try XCTUnwrap(reading(input()))
        XCTAssertEqual(r.coveredGrams, 12)
        XCTAssertEqual(r.activeGrams, 42)
        XCTAssertEqual(r.gapGrams, 30)
        XCTAssertEqual(r.gapUnits, 5)
        XCTAssertEqual(texts(input()).line,
                       "Glucides couverts par l'insuline active : 12 g. Glucides encore actifs : 42 g. Écart : +30 g, soit +5 U.")
    }

    func testZeroInsulinZeroCarbsAndNegativeInsulin() throws {
        let noInsulin = try XCTUnwrap(reading(input(iob: 0)))
        XCTAssertEqual(noInsulin.coveredGrams, 0)
        XCTAssertEqual(noInsulin.gapGrams, 42)
        let noCarbs = try XCTUnwrap(reading(input(cob: 0)))
        XCTAssertEqual(noCarbs.activeGrams, 0)
        XCTAssertEqual(noCarbs.gapGrams, -12)
        XCTAssertNil(noCarbs.suggestedUnits)
        XCTAssertEqual(texts(input(cob: 0)).line,
                       "Glucides couverts par l'insuline active : 12 g. Glucides encore actifs : 0 g. Écart : −12 g, soit −2 U.")
        // Insuline active négative (basale coupée) : comptée 0, pour ne jamais gonfler l'écart.
        XCTAssertEqual(try XCTUnwrap(reading(input(iob: -1))).coveredGrams, 0)
        let nothing = try XCTUnwrap(reading(input(iob: 0, cob: 0)))
        XCTAssertEqual(nothing.verdict, .none)
        XCTAssertEqual(texts(input(iob: 0, cob: 0)).line,
                       "Glucides couverts par l'insuline active : 0 g. Glucides encore actifs : 0 g. Écart : 0 g, soit 0 U.")
    }

    // MARK: Verdict

    func testReadjustmentNeedsBothTheGapAndTheForecastOutOfRange() {
        XCTAssertEqual(reading(input())?.verdict, .moreInsulin)
        XCTAssertEqual(reading(input(at2h: 160))?.verdict, CoverageReading.Verdict.none, "prévision à 2 h dans la cible")
        XCTAssertEqual(reading(input(at2h: 180))?.verdict, CoverageReading.Verdict.none, "borne haute comprise dans la cible")
        // Écart de 10 g exactement : le seuil n'est pas dépassé. 10,2 g : dépassé.
        XCTAssertEqual(reading(input(cob: 22))?.verdict, CoverageReading.Verdict.none)
        XCTAssertEqual(reading(input(cob: 22.2))?.verdict, .moreInsulin)
        XCTAssertEqual(texts(input(at2h: 160)).verdict, "Pas de réajustement manuel nécessaire.")
        XCTAssertNil(texts(input(at2h: 160)).suggestion)
        XCTAssertFalse(texts(input(at2h: 160)).offersBolusScreen)
    }

    func testExcessInsulinAndContradictorySignals() {
        // Plus d'insuline que de glucides (écart −30 g) et prévision à 2 h sous la cible (75 pour une cible à 80).
        var excess = input(iob: 6, cob: 6, at2h: 75)
        XCTAssertEqual(reading(excess)?.verdict, CoverageReading.Verdict.none, "75 reste dans la cible 70 à 180")
        excess.rangeLow = 80
        XCTAssertEqual(reading(excess)?.verdict, .excessInsulin)
        XCTAssertNil(reading(excess)?.suggestedUnits)
        XCTAssertFalse(CoverageTexts.make(CoverageReading.make(excess)).offersBolusScreen)
        // L'écart et la prévision ne vont pas dans le même sens.
        XCTAssertEqual(reading(input(iob: 6, cob: 6, at2h: 220))?.verdict, .contradictory)
        var opposite = input(at2h: 75)
        opposite.rangeLow = 80
        XCTAssertEqual(reading(opposite)?.verdict, .contradictory)
        XCTAssertNil(reading(opposite)?.suggestedUnits)
        XCTAssertFalse(CoverageTexts.make(CoverageReading.make(opposite)).offersBolusScreen)
    }

    func testLowGlucoseNowOrForecastGivesNoQuantityAndNoButton() throws {
        // Glycémie basse, prévision basse à 2 h, ou creux à 90 min entre deux échéances.
        let dip = curve(from: afternoon, [90: 65, 120: 220])
        for low in [input(glucose: 65), input(at2h: 60), input(forecast: dip)] {
            let r = try XCTUnwrap(reading(low))
            XCTAssertEqual(r.verdict, .low)
            XCTAssertNil(r.suggestedUnits)
            let t = CoverageTexts.make(.reading(r))
            XCTAssertFalse(t.offersBolusScreen)
            XCTAssertNil(t.suggestion)
            XCTAssertEqual(t.verdict, "Glycémie basse ou prévue basse dans les 4 h : aucune quantité d'insuline n'est indiquée. Resucre-toi si besoin.")
        }
    }

    func testInsulinAlreadyPlannedGivesNoQuantity() throws {
        let r = try XCTUnwrap(reading(input(planned: true)))
        XCTAssertEqual(r.verdict, .planned)
        XCTAssertNil(r.suggestedUnits)
        let t = CoverageTexts.make(.reading(r))
        XCTAssertEqual(t.verdict, "Pas de réajustement pour l'instant : une dose est déjà en cours ou programmée.")
        XCTAssertFalse(t.offersBolusScreen)
        // Sans écart à combler, la dose programmée ne change rien au verdict.
        XCTAssertEqual(reading(input(at2h: 160, planned: true))?.verdict, CoverageReading.Verdict.none)
    }

    // MARK: Quantité indicative

    func testIndicativeQuantityIsTheGapBoundedByLoop() throws {
        let free = try XCTUnwrap(reading(input()))
        XCTAssertEqual(try XCTUnwrap(free.suggestedUnits), 5, accuracy: 0.001)
        XCTAssertNil(free.limit)
        XCTAssertEqual(texts(input()).suggestion, "Quantité indicative : environ 5 U. Indicatif : Loop calcule la dose au moment du bolus.")
        XCTAssertTrue(texts(input()).offersBolusScreen)

        // Loop recommande moins que l'écart : la quantité ne dépasse jamais sa recommandation.
        let capped = try XCTUnwrap(reading(input(recommendation: 2.13)))
        XCTAssertEqual(capped.verdict, .moreInsulin)
        XCTAssertEqual(try XCTUnwrap(capped.suggestedUnits), 2.1, accuracy: 0.001)
        XCTAssertEqual(capped.limit, .loop)
        XCTAssertEqual(texts(input(recommendation: 2.13)).suggestion,
                       "Quantité indicative : environ 2,1 U, limitée par la recommandation actuelle de Loop. Indicatif : Loop calcule la dose au moment du bolus.")
    }

    func testWithoutLoopRecommendationNoQuantityIsShown() throws {
        let none = try XCTUnwrap(reading(input(recommendation: 0)))
        XCTAssertEqual(none.verdict, .unconfirmed)
        XCTAssertNil(none.suggestedUnits)
        XCTAssertEqual(texts(input(recommendation: 0)).verdict,
                       "Réajustement manuel à vérifier : il manque de l'insuline d'après les glucides actifs, mais Loop ne recommande pas de bolus à cet instant.")
        XCTAssertEqual(reading(input(recommendation: 0.04))?.verdict, .unconfirmed, "sous le pas de la pompe")

        for unknown in [nil, Double.nan, -1] {
            let r = try XCTUnwrap(reading(input(recommendation: unknown)))
            XCTAssertEqual(r.verdict, .unconfirmed)
            XCTAssertNil(r.suggestedUnits)
            let t = CoverageTexts.make(.reading(r))
            XCTAssertEqual(t.verdict, "Réajustement manuel à vérifier : il manque de l'insuline d'après les glucides actifs, mais la recommandation de Loop est indisponible.")
            XCTAssertNil(t.suggestion)
            XCTAssertTrue(t.offersBolusScreen, "l'écran Bolus permet de vérifier")
        }
    }

    func testVeryHighValuesStayBounded() throws {
        // 900 g actifs : écart de 148 U. La quantité reste bornée par Loop, puis par le plafond de 25 U.
        let byLoop = try XCTUnwrap(reading(input(glucose: 450, cob: 900, at2h: 500, recommendation: 12)))
        XCTAssertEqual(try XCTUnwrap(byLoop.suggestedUnits), 12, accuracy: 0.001)
        XCTAssertEqual(byLoop.limit, .loop)
        let byCeiling = try XCTUnwrap(reading(input(glucose: 450, cob: 900, at2h: 500, recommendation: 60)))
        XCTAssertEqual(try XCTUnwrap(byCeiling.suggestedUnits), 25, accuracy: 0.001)
        XCTAssertEqual(byCeiling.limit, .ceiling)
        XCTAssertEqual(texts(input(glucose: 450, cob: 900, at2h: 500, recommendation: 60)).suggestion,
                       "Quantité indicative : environ 25 U, limitée au plafond de 25 U. Indicatif : Loop calcule la dose au moment du bolus.")
        // Insuline active très élevée sans glucides : jamais de quantité d'insuline.
        let insulin = try XCTUnwrap(reading(input(iob: 40, cob: 0)))
        XCTAssertEqual(insulin.gapGrams, -240)
        XCTAssertNil(insulin.suggestedUnits)
    }

    func testNightKeepsTheSameQuantityAndSaysWhy() throws {
        // 02 h 00 à Paris : aucune dose automatique, mais une dose décidée par l'utilisateur part comme le jour.
        let night = input(now: date(2, 0))
        let r = try XCTUnwrap(reading(night))
        XCTAssertTrue(r.night)
        XCTAssertEqual(r.verdict, .moreInsulin)
        XCTAssertEqual(try XCTUnwrap(r.suggestedUnits), 5, accuracy: 0.001)
        let t = CoverageTexts.make(.reading(r))
        XCTAssertTrue(t.offersBolusScreen)
        XCTAssertEqual(t.notes, ["Entre 0 h et 6 h, aucune dose automatique ne part. Un bolus que tu décides part comme le jour."])
        XCTAssertEqual(reading(input())?.night, false)
        XCTAssertEqual(texts(input()).notes, [])
        XCTAssertEqual(CoverageTexts.make(CoverageReading.make(input(now: date(2, 0), at2h: 160))).notes, [],
                       "sans réajustement, pas de rappel sur la nuit")
    }

    // MARK: Donnée absente ou ancienne

    func testMissingOrStaleDataIsUnavailableNeverEstimated() {
        XCTAssertEqual(CoverageReading.make(input(glucose: nil)), .unavailable(.glucose))
        XCTAssertEqual(CoverageReading.make(input(glucose: .nan)), .unavailable(.glucose))
        XCTAssertEqual(CoverageReading.make(input(age: 16 * 60)), .unavailable(.glucose))
        XCTAssertEqual(CoverageReading.make(input(age: -120)), .unavailable(.glucose), "mesure datée dans le futur")
        XCTAssertEqual(CoverageReading.make(input(loopAge: 16 * 60)), .unavailable(.loop))
        XCTAssertEqual(CoverageReading.make(input(loopAge: nil)), .unavailable(.loop))
        XCTAssertEqual(CoverageReading.make(input(iob: nil)), .unavailable(.insulin))
        XCTAssertEqual(CoverageReading.make(input(iob: .nan)), .unavailable(.insulin))
        XCTAssertEqual(CoverageReading.make(input(cob: nil)), .unavailable(.carbs))
        XCTAssertEqual(CoverageReading.make(input(cob: -3)), .unavailable(.carbs))
        XCTAssertEqual(CoverageReading.make(input(ratio: nil)), .unavailable(.ratio))
        XCTAssertEqual(CoverageReading.make(input(ratio: 0)), .unavailable(.ratio))
        XCTAssertEqual(CoverageReading.make(input(ratio: .nan)), .unavailable(.ratio))
        var range = input()
        range.rangeLow = 200
        XCTAssertEqual(CoverageReading.make(range), .unavailable(.range))
        // 15 min exactement : encore fraîche.
        XCTAssertNotNil(reading(input(age: 15 * 60)))

        let t = CoverageTexts.make(.unavailable(.ratio))
        XCTAssertNil(t.line)
        XCTAssertEqual(t.horizons, [])
        XCTAssertNil(t.suggestion)
        XCTAssertFalse(t.offersBolusScreen)
        XCTAssertEqual(t.verdict, "Indisponible : le rapport glucides est absent.")
        XCTAssertEqual(CoverageTexts.make(.unavailable(.glucose)).verdict, "Indisponible : pas de mesure du capteur de moins de 15 min.")
        XCTAssertEqual(CoverageTexts.make(.unavailable(.loop)).verdict, "Indisponible : Loop n'a pas terminé de boucle depuis 15 min.")
        XCTAssertEqual(CoverageTexts.make(.unavailable(.insulin)).verdict, "Indisponible : l'insuline active est inconnue.")
        XCTAssertEqual(CoverageTexts.make(.unavailable(.carbs)).verdict, "Indisponible : les glucides actifs sont inconnus.")
        XCTAssertEqual(CoverageTexts.make(.unavailable(.range)).verdict, "Indisponible : la plage cible est illisible.")
    }

    // MARK: Prévision et marge

    func testMarginsAreMeasuredOrDefault() throws {
        // Écart mesuré à 1 h. À 4 h, rien n'est mesuré : la marge par défaut, jamais sous l'écart mesuré à 3 h.
        let r = try XCTUnwrap(reading(input(errors: [60: 18, 180: 75, 120: .nan])))
        XCTAssertEqual(r.horizons.map(\.minutes), [60, 120, 240])
        XCTAssertEqual(r.horizons.map(\.mgdl), [150, 220, 150])
        XCTAssertEqual(r.horizons.map(\.margin), [18, 45, 75])
        XCTAssertEqual(r.horizons.map(\.measured), [true, false, false])
        XCTAssertEqual(try XCTUnwrap(reading(input())).horizons.map(\.margin), [30, 45, 60])
        XCTAssertEqual(try XCTUnwrap(reading(input(errors: [240: 52, 60: -4]))).horizons.map(\.margin), [30, 45, 52])
    }

    func testMissingHorizonIsUnavailableNeverExtrapolated() throws {
        // Prévision de 3 h : rien à 4 h.
        let short = try XCTUnwrap(reading(input(forecast: curve(from: afternoon, minutes: 180, [120: 220]))))
        XCTAssertEqual(short.horizons.map(\.mgdl), [150, 220, nil])
        XCTAssertEqual(short.verdict, .moreInsulin)
        XCTAssertEqual(CoverageTexts.make(.reading(short)).horizons.last, "Dans 4 h : indisponible.")
        // Aucune prévision, ou prévision trop ancienne (commencée il y a 45 min) : impossible de conclure.
        for forecast in [[], curve(from: afternoon.addingTimeInterval(-45 * 60), minutes: 360, [165: 220])] {
            let r = try XCTUnwrap(reading(input(forecast: forecast)))
            XCTAssertEqual(r.horizons.map(\.mgdl), [nil, nil, nil])
            XCTAssertEqual(r.verdict, .noForecast)
            XCTAssertNil(r.suggestedUnits)
            let t = CoverageTexts.make(.reading(r))
            XCTAssertEqual(t.verdict, "Prévision à 2 h indisponible : impossible de dire s'il faut réajuster.")
            XCTAssertFalse(t.offersBolusScreen)
            XCTAssertNotNil(t.line, "la ligne des glucides reste lisible")
        }
        // Valeur illisible à 2 h : pas de valeur voisine prise à sa place au-delà de la tolérance.
        let hole = curve(from: afternoon).filter { abs($0.date.timeIntervalSince(afternoon) - 7200) > 20 * 60 }
        XCTAssertEqual(try XCTUnwrap(reading(input(forecast: hole))).verdict, .noForecast)
    }

    func testFourHourHorizonUsesTheEndOfACurveStartedTenMinutesAgo() throws {
        // Courbe de 240 min partie de la dernière mesure, il y a 10 min : son dernier point est à 3 h 50.
        let started = curve(from: afternoon.addingTimeInterval(-10 * 60), [130: 220, 240: 133])
        let r = try XCTUnwrap(reading(input(age: 10 * 60, forecast: started)))
        XCTAssertEqual(r.horizons.map(\.mgdl), [150, 220, 133])
    }

    func testTextsInTheDisplayedUnit() {
        let t = CoverageTexts.make(CoverageReading.make(input(errors: [60: 18])))
        XCTAssertEqual(t.horizons, ["Dans 1 h : 150 mg/dL, marge ± 18.",
                                    "Dans 2 h : 220 mg/dL, marge par défaut ± 45.",
                                    "Dans 4 h : 150 mg/dL, marge par défaut ± 60."])
        XCTAssertEqual(t.verdict, "Réajustement manuel nécessaire : il manque de l'insuline pour les glucides actifs.")
        // mmol/L : 150 mg/dL = 8,3 ; 18 mg/dL = 1,0.
        let mmol = CoverageTexts.make(CoverageReading.make(input(errors: [60: 18])), factor: 1 / 18.016, unit: "mmol/L", digits: 1)
        XCTAssertEqual(mmol.horizons.first, "Dans 1 h : 8,3 mmol/L, marge ± 1,0.")
    }

    func testExcessInsulinText() {
        var excess = input(iob: 6, cob: 6, at2h: 75)
        excess.rangeLow = 80
        XCTAssertEqual(CoverageTexts.make(CoverageReading.make(excess)).verdict,
                       "Réajustement manuel nécessaire : il y a plus d'insuline active que de glucides à absorber. Surveille ta glycémie et prends des glucides si besoin.")
        XCTAssertEqual(texts(input(iob: 6, cob: 6, at2h: 220)).verdict,
                       "Signaux contradictoires : l'écart et la prévision à 2 h ne vont pas dans le même sens. Aucune quantité n'est indiquée.")
    }
}
