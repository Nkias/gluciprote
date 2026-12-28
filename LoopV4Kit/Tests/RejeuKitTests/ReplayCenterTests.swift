import XCTest
@testable import LoopV4Kit
@testable import RejeuKit

/// Tests sur des données fictives, générées ici : aucun relevé réel.
final class ReplayCenterTests: XCTestCase {
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 15) -> Date { ReplayFixtures.at(hour, minute, day: day) }

    private func input(_ now: Date, glucose: Double = 250, predicted30: Double = 260, predicted60: Double = 240,
                       iob: Double = 1, correction: Double = 3, ageSeconds: Double = 60,
                       injected: [InjectedBolus] = [], meals: [MealRecord] = [], pilot: Bool = true,
                       trend: Double = 0) -> GhostInput {
        ReplayFixtures.input(now, glucose: glucose, predicted30: predicted30, predicted60: predicted60, iob: iob,
                             correction: correction, ageSeconds: ageSeconds, injected: injected, meals: meals,
                             pilot: pilot, trend: trend)
    }

    /// Même chaîne que l'application, appelée à la main : moteur, proposition, politique fermée.
    private func expected(_ x: GhostInput) -> Double? {
        let journal = GhostJournal.inMemory(keepingHours: 24)
        var rules = GhostRules.rules(for: .closed)
        rules.mealDoses = .proposed
        let d = GhostEngine.run(x, journal: journal, settings: .default, mode: .live, rules: rules, dosesKnownToLoop: true)
        let c = BolusProposals.correctionToValidate(decision: d, mode: .closed, algorithm: .custom,
                                                    loopCorrection: x.loopCorrectionUnits, trioCorrection: nil)
        guard let p = BolusProposals.proposal(from: d, mode: .closed, simulated: false, correction: c, habitMeal: true),
              p.kind == .correction else { return nil }
        let v = ClosedCorrectionPolicy.decide(
            mode: .closed, glucose: d.glucose, predicted30: ClosedCorrectionPolicy.predicted30(x.predicted, now: x.date),
            correction: p.units,
            inMealWindow: ClosedCorrectionPolicy.inMealWindow(lastMeal: ClosedCorrectionPolicy.lastMeal(x.meals, now: x.date), now: x.date),
            sensitivity: x.therapy.sensitivity, insulinOnBoard: x.insulinOnBoard,
            lastInjected: CorrectionPolicy.countedInjections(x.injectedBoluses ?? [], now: x.date).map { $0.0 }.max(),
            injectionsReadable: true, now: x.date, timeZone: x.timeZone)
        if case .send(let u) = v { return u }
        return nil
    }

    private func replayed(_ x: GhostInput) -> Double? {
        let center = ReplayCenter(config: ReplayConfig())
        center.step(x)
        return center.doses.first(where: { $0.kind == .correction })?.units
    }

    /// Le rejeu donne les mêmes décisions que les vraies fonctions sur une grille de cas fictifs.
    func testSameDecisionsAsRealFunctionsOnGrid() {
        var compared = 0, sent = 0
        for hour in [3, 9, 15, 22] {
            for g in [150.0, 195, 230, 320] {
                for p30 in [170.0, 240] {
                    for iob in [0.5, 4, 9] {
                        for corr in [0.0, 1.5, 4] {
                            let x = input(at(hour), glucose: g, predicted30: p30, iob: iob, correction: corr)
                            let want = expected(x)
                            // Sans refus de verrou ni de relecture, le rejeu envoie exactement ce que la chaîne réelle décide.
                            let got = replayed(x)
                            if want != nil, got == nil {
                                // Un refus de verrou est le seul écart permis : il doit alors venir des verrous réels.
                                XCTAssertFalse(SafetyLocks.active(for: x).isEmpty, "\(hour) \(g) \(p30) \(iob) \(corr)")
                            } else {
                                XCTAssertEqual(got, want, "\(hour) \(g) \(p30) \(iob) \(corr)")
                            }
                            compared += 1
                            if got != nil { sent += 1 }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(compared, 4 * 4 * 2 * 3 * 3)
        XCTAssertGreaterThan(sent, 0)
    }

    func testNightSendsNothing() {
        let center = ReplayCenter(config: ReplayConfig())
        center.step(input(at(2), glucose: 300, correction: 4))
        XCTAssertTrue(center.doses.isEmpty)
    }

    func testStaleGlucoseIsRefusedBeforeSending() {
        // 6 minutes sans mesure : la relecture avant envoi refuse (SensorGuard), le calcul seul aurait envoyé.
        let fresh = input(at(15), glucose: 260, predicted30: 270, correction: 4, ageSeconds: 60)
        let stale = input(at(15), glucose: 260, predicted30: 270, correction: 4, ageSeconds: 360)
        XCTAssertNotNil(replayed(fresh))
        let center = ReplayCenter(config: ReplayConfig())
        let step = center.step(stale)
        XCTAssertTrue(center.doses.isEmpty)
        XCTAssertNotEqual(step.reason, .sent)
    }

    func testSpacingAfterOwnSend() {
        let center = ReplayCenter(config: ReplayConfig())
        center.step(input(at(15, 0), correction: 4))
        center.step(input(at(15, 5), correction: 4))
        center.step(input(at(15, 20), correction: 4))
        XCTAssertEqual(center.doses.map(\.date), [at(15, 0), at(15, 20)])
    }

    func testNotPilotedSendsNothing() {
        let center = ReplayCenter(config: ReplayConfig())
        center.step(input(at(15), correction: 4, pilot: false))
        XCTAssertTrue(center.doses.isEmpty)
        XCTAssertEqual(center.steps.first?.reason, .notPiloted)
    }

    func testOutsideMealCorrectionIsReducedAndCapped() {
        let dose = replayed(input(at(15), glucose: 320, predicted30: 330, iob: 0, correction: 9))
        XCTAssertNotNil(dose)
        XCTAssertLessThanOrEqual(dose ?? 99, ClosedCorrectionPolicy.outsideMealMaximum)
    }

    func testFidelityComparison() {
        let real = [RealDose(date: at(10), units: 1), RealDose(date: at(11), units: 0.5)]
        let calc = [ReplayDose(date: at(10).addingTimeInterval(30), units: 1, kind: .correction),
                    ReplayDose(date: at(12), units: 0.7, kind: .correction)]
        let (f, missing, extra) = Fidelity.compare(real: real, calculated: calc)
        XCTAssertEqual(f.found, 1)
        XCTAssertEqual(f.extra, 1)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(extra.count, 1)
        XCTAssertFalse(f.reached)
        XCTAssertEqual(Fidelity.compare(real: real, calculated: calc.dropLast() + [ReplayDose(date: at(11), units: 0.5, kind: .correction)]).0.found, 2)
    }

    func testSingleReductionSendsMoreThanReference() {
        let x = input(at(15), glucose: 300, predicted30: 310, iob: 0, correction: 1.5)
        let reference = replayed(x) ?? 0
        let center = ReplayCenter(config: ReplayConfig(variant: .p1Single))
        center.step(x)
        let single = center.doses.first?.units ?? 0
        XCTAssertGreaterThan(single, reference)
    }

    func testMealEpisodeSuspendsCorrections() {
        let center = ReplayCenter(config: ReplayConfig())
        // Épisode ouvert à la main par un repas proposé : on vérifie seulement qu'un épisode actif bloque les corrections.
        let x = input(at(12), glucose: 260, correction: 4)
        center.step(x)
        XCTAssertFalse(center.doses.isEmpty)
        var episode = AutoMealEpisode(moment: .lunch, mealTime: at(12), start: at(12), estimatedUnits: 6, baselineGlucose: 260)
        episode.sentUnits = 2
        center.forceEpisodeForTests(episode)
        center.step(input(at(12, 30), glucose: 260, correction: 4))
        XCTAssertEqual(center.doses.filter { $0.kind == .correction }.count, 1)
    }

    // MARK: écarts du brouillon avec la vraie chaîne (tests écrits rouges avant la correction)

    /// `realRefusal` reçoit la dose PROPOSÉE (`proposal.units`), pas la dose automatique réduite : 22,9 U de bolus en
    /// 3 h plus 2,5 U proposés dépassent le plafond de 25 U, même si la dose automatique (1 U) passerait.
    func testCeilingIsJudgedOnProposedUnits() {
        let now = at(15)
        let manual = [InjectedBolus(date: now.addingTimeInterval(-3600), units: 22.9, automatic: false)]
        let center = ReplayCenter(config: ReplayConfig())
        let step = center.step(input(now, correction: 5, injected: manual))
        XCTAssertTrue(center.doses.isEmpty)
        XCTAssertEqual(step.reason, .refusedCeiling)
    }

    /// Un refus de verrou ou de plafond n'installe aucun silence (`quietUntil` inchangé dans `consider`) : la boucle
    /// suivante envoie dès que le plafond le permet.
    func testRefusalInstallsNoQuietPeriod() {
        let old = [InjectedBolus(date: at(12, 5), units: 23, automatic: false)]
        let center = ReplayCenter(config: ReplayConfig())
        XCTAssertEqual(center.step(input(at(15, 0), correction: 5, injected: old)).reason, .refusedCeiling)
        XCTAssertEqual(center.step(input(at(15, 10), correction: 5, injected: old)).reason, .sent)
        XCTAssertEqual(center.doses.map(\.date), [at(15, 10)])
    }

    /// La dose rejouée, relue ensuite dans les bolus injectés des entrées, ne compte qu'une fois dans le total de 3 h.
    func testOwnDoseIsNotCountedTwiceInTheCeiling() {
        let meal = [MealRecord(date: at(14), carbs: 40, moment: .lunch)]
        let manual = InjectedBolus(date: at(13), units: 20, automatic: false)
        let center = ReplayCenter(config: ReplayConfig())
        let first = center.step(input(at(15, 0), glucose: 320, predicted30: 330, correction: 4.8, injected: [manual], meals: meal))
        XCTAssertEqual(first.dose?.units ?? 0, 2.4, accuracy: 0.001)
        let own = InjectedBolus(date: at(15, 0), units: 2.4, automatic: true)
        let second = center.step(input(at(15, 20), glucose: 320, predicted30: 330, correction: 4.8, injected: [manual, own], meals: meal))
        XCTAssertEqual(second.reason, .sent)
        XCTAssertEqual(second.dose?.units ?? 0, 2.0, accuracy: 0.001)
    }

    /// Une part de repas refusée (insuline active au-dessus de 8 U pour un épisode hors repas) ne ferme pas l'épisode :
    /// le vrai code réessaie aux boucles suivantes (`autoMealSend`).
    func testRefusedMealPartKeepsTheEpisodeOpen() {
        let center = ReplayCenter(config: ReplayConfig())
        var episode = AutoMealEpisode(moment: .lunch, mealTime: at(12), start: at(12), estimatedUnits: 6, baselineGlucose: 200)
        episode.offMeal = true
        episode.sentUnits = 1
        episode.parts = 1
        episode.lastSend = at(12)
        episode.lastSendGlucose = 200
        episode.riseSeen = true
        center.forceEpisodeForTests(episode)
        center.step(input(at(12, 30), glucose: 230, iob: 9, correction: 0))
        XCTAssertTrue(center.doses.isEmpty)
        XCTAssertEqual(center.autoMeal?.isActive, true)
        let next = center.step(input(at(12, 35), glucose: 232, iob: 5, correction: 0))
        XCTAssertEqual(next.dose?.kind, .mealPart)
        XCTAssertEqual(next.dose?.units ?? 0, 5, accuracy: 0.001)
    }
}
