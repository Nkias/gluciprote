import XCTest
@testable import LoopV4Kit

/// Pilotage réel par l'algorithme sur mesure (15/11/2026) : ses doses passées sont inscrites dans Loop, elles ne
/// doivent pas être retranchées une deuxième fois de la correction.
final class LivePilotTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    private func input(_ now: Date, loopCorrection: Double) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 240) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 240) }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                          loopCorrectionUnits: loopCorrection, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                 maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future)
    }

    private func journalWithPastDose(_ units: Double, at date: Date) -> GhostJournal {
        let journal = GhostJournal.inMemory()
        journal.append(GhostDecision(date: date, correctionUnits: units, mealUnits: 0, locks: [], detectedMeal: nil,
                                     reason: "", realBolusUnits: 0, glucose: 240, insulinOnBoard: 0,
                                     needsValidation: false, alert: nil, episode: nil, insufficientHistory: false,
                                     algorithmVersion: "test", enteredMeals: []), now: date)
        return journal
    }

    func testPastDoseIsNotSubtractedTwiceWhenLoopKnowsIt() {
        let now = at(15, 0)
        // Loop demande encore 1,5 U : sa correction tient déjà compte de la dose de 1 U envoyée il y a 20 min.
        let simulated = GhostEngine.decide(input(now, loopCorrection: 1.5),
                                           journal: journalWithPastDose(1, at: now.addingTimeInterval(-1200)), mode: .live)
        let real = GhostEngine.decide(input(now, loopCorrection: 1.5),
                                      journal: journalWithPastDose(1, at: now.addingTimeInterval(-1200)), mode: .live,
                                      dosesKnownToLoop: true)
        XCTAssertLessThanOrEqual(simulated.correctionUnits, 0.5 + 1e-9, "simulation : la dose passée est retranchée")
        XCTAssertGreaterThan(real.correctionUnits, simulated.correctionUnits, "réel : elle n'est pas retranchée deux fois")
        XCTAssertLessThanOrEqual(real.correctionUnits, 1.5 + 1e-9, "jamais plus que la correction de Loop")
    }
}

/// R7-bis (06/12/2026) : une décision jamais injectée ne bloque pas la correction suivante ; une dose injectée, si.
final class InjectedSpacingTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: h, minute: m))!
    }

    private func input(_ now: Date, injected: [InjectedBolus]?) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: 223) }
        let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: 223) }
        var result = GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                                loopCorrectionUnits: 4.15, sensorReliable: true, pumpReachable: true, reservoir: 100,
                                bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                                therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70,
                                                       maxBolus: 10),
                                realBolusUnits: 0, predictedInsulinOnly: future)
        result.injectedBoluses = injected
        return result
    }

    /// Journal : la décision de 10 h 46 (0,75 U calculée, proposée puis retirée, jamais injectée).
    private func journal() -> GhostJournal {
        let journal = GhostJournal.inMemory()
        let date = at(10, 46)
        journal.append(GhostDecision(date: date, correctionUnits: 0.75, mealUnits: 0, locks: [], detectedMeal: nil,
                                     reason: "", realBolusUnits: 0, glucose: 193, insulinOnBoard: 5.9,
                                     needsValidation: false, alert: nil, episode: nil, insufficientHistory: false,
                                     algorithmVersion: "test", enteredMeals: []), now: date)
        return journal
    }

    func testDecisionNeverInjectedDoesNotSpaceTheNextCorrection() {
        let now = at(10, 59)
        let decision = GhostEngine.decide(input(now, injected: []), journal: journal(), mode: .live, dosesKnownToLoop: true)
        XCTAssertGreaterThan(decision.correctionUnits, 0, decision.reason)
    }

    func testInjectedDoseSpacesTheNextCorrection() {
        let now = at(10, 59)
        let dose = InjectedBolus(date: at(10, 46), units: 0.75, automatic: true)
        let decision = GhostEngine.decide(input(now, injected: [dose]), journal: journal(), mode: .live, dosesKnownToLoop: true)
        XCTAssertEqual(decision.correctionUnits, 0)
        XCTAssertTrue(decision.reason.contains("trop récente"), decision.reason)
    }

    func testUnreadDoseStoreKeepsTheCautiousHistory() {
        let now = at(10, 59)
        let decision = GhostEngine.decide(input(now, injected: nil), journal: journal(), mode: .live, dosesKnownToLoop: true)
        XCTAssertEqual(decision.correctionUnits, 0, "dans le doute, moins d'insuline")
    }

    func testOldManualBolusIsNotACorrection() {
        let now = at(10, 59)
        let meal = InjectedBolus(date: at(9, 0), units: 6, automatic: false)
        let recentMeal = InjectedBolus(date: at(10, 50), units: 3, automatic: false)
        XCTAssertEqual(CorrectionPolicy.countedInjections([meal], now: now).count, 0)
        XCTAssertEqual(CorrectionPolicy.countedInjections([meal, recentMeal], now: now).count, 1)
        let auto = InjectedBolus(date: at(9, 0), units: 1, automatic: true)
        XCTAssertEqual(CorrectionPolicy.countedInjections([auto], now: now).count, 1)
    }
}
