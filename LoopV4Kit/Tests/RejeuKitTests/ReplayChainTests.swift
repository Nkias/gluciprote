import XCTest
@testable import LoopV4Kit
@testable import RejeuKit

/// Enchaînement rejoué : gestes de l'utilisateur lus dans les journaux, épisodes de repas, pistes P1 à P3.
/// Données fictives seulement.
final class ReplayChainTests: XCTestCase {
    private func at(_ hour: Int, _ minute: Int = 0) -> Date { ReplayFixtures.at(hour, minute) }
    private func input(_ now: Date, glucose: Double = 250, predicted30: Double = 260, iob: Double = 1,
                       correction: Double = 3, injected: [InjectedBolus]? = [], meals: [MealRecord] = [],
                       pilot: Bool = true, sensitivity: Double = 50) -> GhostInput {
        ReplayFixtures.input(now, glucose: glucose, predicted30: predicted30, iob: iob, correction: correction,
                             injected: injected, meals: meals, pilot: pilot, sensitivity: sensitivity)
    }

    private func dose(_ variant: ReplayVariant, _ x: GhostInput) -> Double? {
        let center = ReplayCenter(config: ReplayConfig(variant: variant))
        return center.step(x).dose?.units
    }

    // MARK: annonces « Je mange » et question « Apéro ou goûter ? »

    /// Une annonce faite APRÈS la boucle n'existait pas encore : elle ne bloque pas le départ du repas automatique.
    func testAnnouncementMadeAfterTheLoopDoesNotBlockTheStart() {
        let now = at(8)
        let x = input(now, glucose: 180, iob: 0.5, correction: 0)
        let center = ReplayCenter(config: ReplayConfig(announcements: [now.addingTimeInterval(33)]))
        let started = center.startAutoMeal(units: 2, moment: .breakfast, input: x, now: now)
        XCTAssertEqual(center.autoMeal?.isActive, true)
        XCTAssertEqual(started.dose?.kind, .mealPart)
        XCTAssertEqual(started.dose?.units ?? 0, 0.8, accuracy: 0.001)
    }

    /// Une annonce de moins de 3 h couvre déjà le repas habituel (`AnnouncedMeal.blocksHabitualMeal`).
    func testAnnouncementOfLessThanThreeHoursBlocksTheStart() {
        let now = at(8)
        let x = input(now, glucose: 180, iob: 0.5, correction: 0)
        let recent = ReplayCenter(config: ReplayConfig(announcements: [now.addingTimeInterval(-3600)]))
        XCTAssertEqual(recent.startAutoMeal(units: 2, moment: .breakfast, input: x, now: now).reason, .mealRefused)
        XCTAssertNil(recent.autoMeal)
        let old = ReplayCenter(config: ReplayConfig(announcements: [now.addingTimeInterval(-3 * 3600 - 1)]))
        XCTAssertNotEqual(old.startAutoMeal(units: 2, moment: .breakfast, input: x, now: now).reason, .mealRefused)
    }

    /// La question « Apéro ou goûter ? » posée par l'application hors boucle fermée (journal des actions) retient
    /// pendant 90 min tout départ sur l'alerte hors horaire (`handleOffMealRise`, `snackAskedAt`).
    func testSnackQuestionAskedOutsideClosedLoopHoldsTheNextStart() {
        let now = at(16)
        let x = input(now, glucose: 180, iob: 0.5, correction: 0)
        let free = ReplayCenter(config: ReplayConfig())
        var treated: ReplayCenter.Outcome?
        free.handleOffMealRise(alert: .unusualTime, input: x, mealActive: false, now: now, outcome: &treated)
        XCTAssertNotNil(treated, "sans question posée, l'alerte est traitée (départ prudent ou refus motivé)")

        let asked = ReplayCenter(config: ReplayConfig(events: [.snackAsked(date: now.addingTimeInterval(-8 * 60))]))
        asked.step(input(now.addingTimeInterval(-5 * 60), pilot: false))
        var held: ReplayCenter.Outcome?
        asked.handleOffMealRise(alert: .unusualTime, input: x, mealActive: false, now: now, outcome: &held)
        XCTAssertNil(held)
        XCTAssertNil(asked.autoMeal)
    }

    // MARK: gestes de l'utilisateur lus dans le journal des actions

    /// « Je mange » ouvre un épisode annoncé : aucune correction ne part tant qu'il est en cours.
    func testAnnouncedMealSuspendsCorrections() {
        let start = at(12)
        let event = ReplayEvent.announcedMeal(.init(date: start, type: .usual, estimatedUnits: 6, baselineGlucose: 150,
                                                    sentFirst: 3))
        let center = ReplayCenter(config: ReplayConfig(events: [event]))
        let mine = [InjectedBolus(date: start, units: 3, automatic: false)]
        let step = center.step(input(at(12, 5), glucose: 160, correction: 4, injected: mine))
        XCTAssertEqual(center.autoMeal?.isActive, true)
        XCTAssertEqual(center.autoMeal?.sentUnits ?? 0, 3, accuracy: 0.001)
        XCTAssertTrue(center.doses.filter { $0.kind == .correction }.isEmpty)
        XCTAssertEqual(step.reason, .mealWaiting)
    }

    /// Une dose décidée par l'utilisateur installe 30 min de silence (`quietAfterRefusal`).
    func testUserDoseInstallsThirtyMinutesOfQuiet() {
        let center = ReplayCenter(config: ReplayConfig(events: [.userDose(date: at(15, 0), units: 4, inEpisode: false)]))
        XCTAssertEqual(center.step(input(at(15, 5), correction: 4)).reason, .quiet)
        XCTAssertEqual(center.step(input(at(15, 25), correction: 4)).reason, .quiet)
        XCTAssertEqual(center.step(input(at(15, 35), correction: 4)).reason, .sent)
    }

    /// Une boucle sans pilotage (boucle ouverte, pompe simulée) ferme l'épisode en cours (`stepAutoMeal`).
    func testLoopWithoutPilotClosesTheEpisode() {
        let center = ReplayCenter(config: ReplayConfig())
        center.forceEpisodeForTests(ReplayFixtures.offMealEpisode(start: at(12)))
        center.step(input(at(12, 10), pilot: false))
        XCTAssertEqual(center.autoMeal?.isActive, false)
        XCTAssertEqual(center.episodes.last?.endReason, .refused)
    }

    /// Un repas saisi envoyé par Loop pendant l'épisode le ferme (« bolus fait par l'utilisateur »), même si le journal
    /// d'insuline marque ce bolus « automatique » ; un reste compté dans l'épisode ne le ferme pas.
    func testUserDecidedDoseOutsideTheEpisodeEndsIt() {
        let loopSent = [InjectedBolus(date: at(12, 3), units: 3, automatic: true)]
        let outside = ReplayCenter(config: ReplayConfig(events: [.userDose(date: at(12, 3), units: 3, inEpisode: false)]))
        outside.forceEpisodeForTests(ReplayFixtures.offMealEpisode(start: at(12)))
        outside.step(input(at(12, 5), glucose: 205, correction: 0, injected: loopSent))
        XCTAssertEqual(outside.episodes.last?.endReason, .userBolus)

        let inside = ReplayCenter(config: ReplayConfig(events: [.userDose(date: at(12, 3), units: 3, inEpisode: true)]))
        inside.forceEpisodeForTests(ReplayFixtures.offMealEpisode(start: at(12)))
        inside.step(input(at(12, 5), glucose: 205, correction: 0, injected: loopSent))
        XCTAssertEqual(inside.autoMeal?.isActive, true)
        XCTAssertEqual(inside.autoMeal?.sentUnits ?? 0, 4, accuracy: 0.001)
    }

    /// Chaque boucle est rejouée avec les réglages en vigueur à sa date.
    func testSettingsFollowTheirAdoptionDates() {
        let older = AlgorithmSettings(version: 2, preBolusShare: 0.25)
        let newer = AlgorithmSettings(version: 3, preBolusShare: 0.35)
        var config = ReplayConfig(settings: .default)
        config.settingsHistory = [SettingsAdoption(date: at(10), settings: older), SettingsAdoption(date: at(14), settings: newer)]
        let center = ReplayCenter(config: config)
        XCTAssertEqual(center.settings(at: at(9)), .default)
        XCTAssertEqual(center.settings(at: at(12)), older)
        XCTAssertEqual(center.settings(at: at(14)), newer)
    }

    // MARK: pistes

    /// Le moteur ne lit l'insuline active que pour le verrou V4 : sous la limite, sa décision n'en dépend pas. C'est ce
    /// qui permet de calculer « V4 levé » (pistes 2 et 3) avec le vrai moteur, sur une entrée ramenée à la limite.
    func testEngineReadsInsulinOnBoardOnlyForV4() {
        for glucose in [150.0, 230, 320] {
            for correction in [0.0, 1.5, 4] {
                let low = ReplayFixtures.decision(input(at(15), glucose: glucose, iob: 0, correction: correction))
                for iob in [3.0, SafetyLocks.highIOBLimit] {
                    let d = ReplayFixtures.decision(input(at(15), glucose: glucose, iob: iob, correction: correction))
                    XCTAssertFalse(d.locks.contains(.highIOB))
                    XCTAssertEqual(d.correctionUnits, low.correctionUnits, "\(glucose) \(correction) \(iob)")
                    XCTAssertEqual(d.proposedMealUnits, low.proposedMealUnits)
                    XCTAssertEqual(d.mealUnits, low.mealUnits)
                    XCTAssertEqual(d.locks, low.locks)
                    XCTAssertEqual(d.alert, low.alert)
                    XCTAssertEqual(d.needsValidation, low.needsValidation)
                }
                let above = ReplayFixtures.decision(input(at(15), glucose: glucose, iob: 9, correction: correction))
                XCTAssertTrue(above.locks.contains(.highIOB))
            }
        }
    }

    /// Piste 1 : hors repas, une seule réduction (la correction part entière, 5 U au plus) ou la variante
    /// intermédiaire (60 %, 3 U au plus) ; le plancher de 110 reste. Dans les 2 h d'un repas, rien ne change.
    func testP1VariantsFollowTheirDefinition() {
        let x = input(at(15), glucose: 320, predicted30: 330, iob: 0, correction: 9)
        let decision = ReplayFixtures.decision(x)
        let asked = BolusProposals.correctionToValidate(decision: decision, mode: .closed, algorithm: .custom,
                                                        loopCorrection: x.loopCorrectionUnits, trioCorrection: nil)
        let proposed = BolusProposals.proposal(from: decision, mode: .closed, simulated: false, correction: asked,
                                               habitMeal: true)?.units ?? 0
        XCTAssertGreaterThan(proposed, 0)
        func rule(_ correction: Double, meal: Bool) -> Double {
            ClosedCorrectionPolicy.automaticUnits(correction: correction, inMealWindow: meal, glucose: 320, sensitivity: 50,
                                                  insulinOnBoard: 0)
        }
        let reference = dose(.reference, x) ?? 0, single = dose(.p1Single, x) ?? 0, middle = dose(.p1Intermediate, x) ?? 0
        XCTAssertEqual(reference, rule(proposed, meal: false), accuracy: 0.001)
        XCTAssertEqual(single, rule(proposed, meal: true), accuracy: 0.001)
        XCTAssertEqual(middle, rule(min(proposed * 0.6, 3), meal: true), accuracy: 0.001)
        XCTAssertLessThan(reference, middle)
        XCTAssertLessThan(middle, single)
        XCTAssertLessThanOrEqual(middle, 3)

        let meal = [MealRecord(date: at(14), carbs: 40, moment: .lunch)]
        let after = input(at(15), glucose: 320, predicted30: 330, iob: 0, correction: 9, meals: meal)
        XCTAssertEqual(dose(.p1Single, after), dose(.reference, after))
        XCTAssertEqual(dose(.p1Intermediate, after), dose(.reference, after))
    }

    /// Piste 2 : V4 ne bloque plus sous le plafond calculé, max(8, (glycémie − 110) ÷ sensibilité), et bloque au-dessus.
    func testP2LiftsV4OnlyUnderTheComputedCeiling() {
        XCTAssertEqual(ReplayVariant.computedCeiling(glucose: 320, sensitivity: 20), 10.5, accuracy: 1e-9)
        XCTAssertEqual(ReplayVariant.computedCeiling(glucose: 320, sensitivity: 50), SafetyLocks.highIOBLimit)
        XCTAssertEqual(ReplayVariant.computedCeiling(glucose: nil, sensitivity: 20), SafetyLocks.highIOBLimit)
        let under = input(at(15), glucose: 320, predicted30: 330, iob: 9, correction: 4, sensitivity: 20)
        XCTAssertNil(dose(.reference, under))
        XCTAssertNotNil(dose(.p2, under))
        let over = input(at(15), glucose: 320, predicted30: 330, iob: 11, correction: 4, sensitivity: 20)
        XCTAssertNil(dose(.p2, over))
        // Sensibilité de 50 : le plafond calculé vaut 8 U, comme l'application.
        XCTAssertNil(dose(.p2, input(at(15), glucose: 320, predicted30: 330, iob: 9, correction: 4)))
    }

    /// Piste 3, parts : un épisode parti hors repas n'est plus retenu par les 8 U de V4 (les 18 U du repas restent).
    func testP3SendsOffMealPartsUnderV4() {
        func part(_ variant: ReplayVariant, iob: Double) -> ReplayStep {
            let center = ReplayCenter(config: ReplayConfig(variant: variant))
            center.forceEpisodeForTests(ReplayFixtures.offMealEpisode(start: at(12)))
            return center.step(input(at(12, 30), glucose: 230, iob: iob, correction: 0))
        }
        XCTAssertNil(part(.reference, iob: 9).dose)
        XCTAssertEqual(part(.p3, iob: 9).dose?.kind, .mealPart)
        XCTAssertNil(part(.p3, iob: 19).dose, "le plafond de 18 U du repas reste")
    }

    /// Piste 2, parts : la limite d'insuline active d'un épisode parti hors repas est celle de V4. Elle suit donc le
    /// plafond calculé, (300 − 110) ÷ 20 = 9,5 U ici, et bloque au-dessus.
    func testP2UsesTheComputedCeilingForOffMealParts() {
        func part(_ variant: ReplayVariant, iob: Double) -> ReplayStep {
            let center = ReplayCenter(config: ReplayConfig(variant: variant))
            center.forceEpisodeForTests(ReplayFixtures.offMealEpisode(start: at(12)))
            return center.step(input(at(12, 30), glucose: 300, iob: iob, correction: 0, sensitivity: 20))
        }
        XCTAssertNil(part(.reference, iob: 9).dose)
        XCTAssertEqual(part(.p2, iob: 9).dose?.kind, .mealPart)
        XCTAssertNil(part(.p2, iob: 10).dose)
    }

    /// Piste 3, ouverture : sous V4, un repas que le moteur proposerait sans V4 ouvre un épisode prudent ; sans repas
    /// proposé, la correction reste bloquée par V4.
    func testP3OpensAMealUnderV4AndKeepsCorrectionsBlocked() {
        let x = input(at(13), glucose: 300, iob: 9, correction: 4, sensitivity: 20)
        func center(_ variant: ReplayVariant, meal: Double) -> ReplayCenter {
            let c = ReplayCenter(config: ReplayConfig(variant: variant))
            c.engineForTests = { input in
                var d = ReplayFixtures.decision(input)
                d.correctionUnits = 0
                d.alert = nil
                if input.insulinOnBoard > SafetyLocks.highIOBLimit {
                    d.locks = [.highIOB]
                    d.proposedMealUnits = 0
                } else {
                    d.locks = []
                    d.proposedMealUnits = meal
                }
                return d
            }
            return c
        }
        let reference = center(.reference, meal: 2)
        XCTAssertEqual(reference.step(x).reason, .noProposal)
        XCTAssertNil(reference.autoMeal)

        let opened = center(.p3, meal: 2)
        let step = opened.step(x)
        XCTAssertTrue(step.mealSignal, "le moteur, V4 levé, propose un repas : la boucle le dit")
        XCTAssertFalse(center(.reference, meal: 2).step(x).mealSignal)
        XCTAssertEqual(opened.autoMeal?.isActive, true)
        XCTAssertEqual(opened.autoMeal?.offMeal, true)
        // Plan prudent inchangé (`OffMealRise.guardedUnits`) : (300 − 100) ÷ 20 − 9 = 1 U au plus.
        XCTAssertEqual(opened.autoMeal?.estimatedUnits ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(step.dose?.kind, .mealPart)

        let none = center(.p3, meal: 0)
        XCTAssertEqual(none.step(x).reason, .noProposal)
        XCTAssertTrue(none.doses.isEmpty)
    }

    // MARK: historique qui suit les doses rejouées, glycémie simulée

    func testInjectedHistoryReplacesMatchedAutomaticBoluses() {
        let real = [InjectedBolus(date: at(10), units: 4, automatic: false),
                    InjectedBolus(date: at(11).addingTimeInterval(4), units: 1, automatic: true),
                    InjectedBolus(date: at(11, 30), units: 2, automatic: true)]
        let own = [ReplayDose(date: at(11), units: 1, kind: .correction), ReplayDose(date: at(11, 40), units: 0.5, kind: .correction)]
        let seen = ReplayHistory.injected(real: real, replaced: [own[0]], own: own, now: at(12)) ?? []
        XCTAssertEqual(seen.map(\.units), [4, 1, 2, 0.5])
        XCTAssertEqual(seen.map(\.date), [at(10), at(11), at(11, 30), at(11, 40)])
        XCTAssertEqual(seen.map(\.automatic), [false, true, true, true])
        XCTAssertNil(ReplayHistory.injected(real: nil, replaced: own, own: own, now: at(12)))
        // Comme l'application, qui lit les bolus des 3 dernières heures, une dose rejouée plus ancienne n'y figure plus.
        XCTAssertEqual((ReplayHistory.injected(real: [], replaced: [], own: own, now: at(14, 30)) ?? []).map(\.units), [0.5])
        XCTAssertEqual((ReplayHistory.injected(real: [], replaced: [], own: own, now: at(16)) ?? []).map(\.units), [])
        // Une dose rejouée datée après la boucle n'y figure pas encore.
        XCTAssertEqual((ReplayHistory.injected(real: [], replaced: [], own: own, now: at(11, 20)) ?? []).map(\.units), [1])
    }

    func testShiftAppliesTheDoseDifferenceToTheInput() {
        let base = input(at(12), glucose: 250, predicted30: 260, iob: 1)
        var same = base
        let dose = ReplayDose(date: at(11), units: 1, kind: .correction)
        ReplayHistory.shift(&same, own: [dose], baseline: [dose])
        XCTAssertEqual(same.insulinOnBoard, base.insulinOnBoard)
        XCTAssertEqual(same.glucose.map(\.mgdl), base.glucose.map(\.mgdl))

        var more = base
        ReplayHistory.shift(&more, own: [dose], baseline: [])
        let curve = base.curves.curve(at: at(11))
        let done = curve.cumulativeEffect(minutes: 60)
        XCTAssertEqual(more.insulinOnBoard, 1 + (1 - done), accuracy: 1e-9)
        let last = base.glucose.max { $0.date < $1.date }!
        let shifted = more.glucose.max { $0.date < $1.date }!
        XCTAssertEqual(shifted.mgdl, last.mgdl - curve.cumulativeEffect(minutes: last.date.timeIntervalSince(at(11)) / 60) * 50,
                       accuracy: 1e-9)
        XCTAssertLessThan(more.predicted[5].mgdl, base.predicted[5].mgdl)
        // Loop aurait demandé d'autant moins : sa correction baisse de l'insuline en plus, sans passer sous zéro.
        XCTAssertEqual(more.loopCorrectionUnits, base.loopCorrectionUnits - 1, accuracy: 1e-9)
        var much = base
        ReplayHistory.shift(&much, own: [ReplayDose(date: at(11), units: 5, kind: .correction)], baseline: [])
        XCTAssertEqual(much.loopCorrectionUnits, 0)

        var less = base
        ReplayHistory.shift(&less, own: [], baseline: [dose])
        XCTAssertEqual(less.insulinOnBoard, 1 - (1 - done), accuracy: 1e-9)
        XCTAssertEqual(less.loopCorrectionUnits, base.loopCorrectionUnits + 1, accuracy: 1e-9)
    }

    /// Une variante identique à la base ne change aucune dose : refus automatique « aucune dose changée ».
    func testIdenticalVariantChangesNoDose() {
        let inputs = (0..<10).map { input(at(15).addingTimeInterval(Double($0) * 300), correction: 4) }
        let measure = ReplayRunner.measure(inputs, config: ReplayConfig(), variants: [.reference, .p1Single])
        XCTAssertFalse(measure.base.doses.isEmpty)
        let same = measure.tracks[0]
        XCTAssertEqual(same.result.doses, measure.base.doses)
        XCTAssertEqual(same.simulated.changedLoops, 0)
        XCTAssertEqual(same.simulated.refusals, [.noChange])
        let single = measure.tracks[1]
        XCTAssertGreaterThan(single.simulated.changedLoops, 0)
        XCTAssertGreaterThan(single.simulated.extraUnits, 0)
        XCTAssertFalse(single.simulated.refusals.contains(.noChange))
    }

    /// Glycémie simulée : la formule de `DailyDebrief.replay`, réelle − insuline en plus × effet produit × sensibilité.
    func testSimulatedGlucoseFollowsTheDebriefMethod() {
        let inputs = (0...12).map { input(at(12).addingTimeInterval(Double($0) * 300), glucose: 75, correction: 0) }
        var extra = [Double](repeating: 0, count: inputs.count)
        extra[0] = 1
        let g = SimulatedGlucose.evaluate(inputs: inputs, extra: extra)
        let effect = inputs[0].curves.curve(at: inputs[0].date).cumulativeEffect(minutes: 60)
        XCTAssertEqual(g.changedLoops, 1)
        XCTAssertEqual(g.extraUnits, 1)
        XCTAssertEqual(g.measuredLoops, 13)
        XCTAssertEqual(g.minimumActual ?? 0, 75, accuracy: 1e-9)
        XCTAssertEqual(g.minimumSimulated ?? 0, 75 - effect * 50, accuracy: 1e-9)
        XCTAssertEqual(g.actualTimeInRange ?? 0, 1, accuracy: 1e-9)
        XCTAssertLessThan(g.simulatedTimeInRange ?? 1, 1)
        XCTAssertGreaterThan(g.hypoLoops, 0)
        XCTAssertEqual(g.hypoCreatedLoops, g.hypoLoops)
        XCTAssertEqual(g.hypoEpisodes, 1)
        XCTAssertEqual(g.hypoDates.count, g.hypoLoops)
        XCTAssertTrue(g.hypoDates.allSatisfy { $0 > inputs[0].date })
        XCTAssertFalse(g.expiredDifference)
        XCTAssertEqual(g.refusals, [.hypo, .timeInRange])

        // Une dose en MOINS ne crée pas d'hypoglycémie ; au-delà de la durée d'action, le rejeu n'est plus concluant.
        let long = [input(at(8), glucose: 150, correction: 0), input(at(18), glucose: 150, correction: 0)]
        let fewer = SimulatedGlucose.evaluate(inputs: long, extra: [-1, 0])
        XCTAssertEqual(fewer.hypoLoops, 0)
        XCTAssertTrue(fewer.expiredDifference)
        XCTAssertEqual(fewer.refusals, [.inconclusive])
    }
}
