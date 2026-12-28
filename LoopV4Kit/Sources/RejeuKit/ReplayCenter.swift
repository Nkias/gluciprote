// RejeuKit : rejeu fidèle des corrections et des repas automatiques (lots A et B de la V106).
//
// `BolusProposalCenter` (côté Loop) dépend de LoopKit et ne se compile pas sur le Mac. Ce fichier reproduit donc son
// ENCHAÎNEMENT, dans le même ordre, en appelant les vraies fonctions de LoopV4Kit : aucune règle de dose n'est
// réécrite ici. Chaque étape cite la fonction de l'application qu'elle reprend.
//
// Ce que le rejeu porte en plus du moteur pur (les quatre manques du premier banc) :
//  1. les épisodes de repas (`stepAutoMeal`, `startAutoMeal`, `autoMealSend`, `handleOffMealRise`) ;
//  2. les silences et les propositions closes (`quietUntil`, `isQuiet`) ;
//  3. les réservations d'insuline ajoutées à l'insuline active (`SplitBolusRunner`, `RemainderReserveLedger`) ;
//  4. la relecture juste avant l'envoi (`v4RegisterAutomaticCorrectionSender`, `AutoSendRecheck`).
//
// Ce qui n'est pas calculable depuis les entrées des boucles vient des journaux, comme un fait (`ReplayEvent`) :
// « Je mange », doses décidées par l'utilisateur, propositions closes à la main, réservations.
//
// Non modélisé, et dit dans le rapport : une dose de repas retenue (`heldMeal`), une proposition en attente en mode
// semi-fermé (`pending`, `review`), l'écran Face ID ouvert (`countdownSuspends`), le rappel horaire de Gluciprote
// (`habitualReminder`), un envoi que la pompe refuse après la relecture.
import Foundation
import LoopV4Kit

public final class ReplayCenter {
    public let config: ReplayConfig
    public private(set) var doses: [ReplayDose] = []
    public private(set) var steps: [ReplayStep] = []
    /// Épisodes de repas clos, dans l'ordre.
    public private(set) var episodes: [AutoMealEpisode] = []
    public private(set) var autoMeal: AutoMealEpisode?

    private let journal = GhostJournal.inMemory(keepingHours: 24)
    private let rules: GhostRules
    private var quietUntil: Date?
    private var lastAutomaticCorrection: Date?
    private var snackAskedAt: Date?
    private var latestDecisionGlucose: Double?
    private var waitingEvents: [ReplayEvent]
    private var lastEngineNote: String?
    private var lastMealSignal = false
    private let adoptions: [SettingsAdoption]
    private var reservations: [(from: Date, to: Date, units: Double)] = []

    public init(config: ReplayConfig) {
        self.config = config
        // `GhostConnector.runGhost` : règles du mode fermé, dose de repas seulement proposée quand l'algorithme pilote.
        var closed = GhostRules.rules(for: .closed)
        closed.mealDoses = .proposed
        rules = closed
        waitingEvents = config.events.sorted { $0.date < $1.date }
        adoptions = config.settingsHistory.sorted { $0.date < $1.date }
    }

    /// Réglages de l'algorithme en vigueur à `date` (`AlgorithmSettingsStore` : la dernière adoption faite avant).
    func settings(at date: Date) -> AlgorithmSettings {
        adoptions.last(where: { $0.date <= date })?.settings ?? config.settings
    }

    private func note(_ decision: GhostDecision) {
        lastMealSignal = decision.proposedMealUnits > 0 || decision.alert != nil
        lastEngineNote = "moteur : correction \(ReplayReport.number(decision.correctionUnits)) U, repas proposé "
            + "\(ReplayReport.number(decision.proposedMealUnits)) U"
            + (decision.alert.map { ", alerte \($0.rawValue)" } ?? "")
            + (decision.locks.isEmpty ? "" : ", verrous " + decision.locks.map(\.rawValue).joined(separator: " "))
            + " ; " + decision.reason
    }

    /// Tests seulement : place un épisode de repas en cours.
    public func forceEpisodeForTests(_ episode: AutoMealEpisode) { autoMeal = episode }

    /// Tests seulement : remplace le moteur par une décision fictive, pour poser un cas (repas proposé sous V4) que le
    /// vrai moteur ne rend qu'avec un long historique. nil partout ailleurs : le vrai moteur décide.
    var engineForTests: ((GhostInput) -> GhostDecision)?

    /// `GhostConnector.customPilotNote` : la note que le connecteur pose quand l'algorithme sur mesure pilote une vraie
    /// pompe (`origin.liveCustom` : mode non ouvert, pompe réelle).
    public static let customPilotNote = "algorithme sur mesure aux commandes"

    public static func isPiloted(_ input: GhostInput) -> Bool {
        input.notes?.contains(customPilotNote) == true
    }

    // MARK: - Une boucle

    @discardableResult
    public func step(_ x: GhostInput) -> ReplayStep {
        let now = x.date
        applyEvents(upTo: now, input: x)
        guard Self.isPiloted(x) else {
            // Sans pilotage, le moteur tourne en simulation (`mode: .ghost`) et un épisode en cours s'arrête
            // (`stepAutoMeal` : « boucle ouverte » ou « pompe plus pilotée par Loop »).
            let decision = GhostEngine.run(x, journal: journal, settings: settings(at: now), mode: .ghost,
                                           rules: GhostRules.rules(for: .open))
            latestDecisionGlucose = decision.glucose
            note(decision)
            if autoMeal?.isActive == true { endAutoMeal(.refused, now: now) }
            return record(x, piloted: false, Outcome(.notPiloted), decision.glucose)
        }
        let decision = engineDecision(x)
        latestDecisionGlucose = decision.glucose
        note(decision)
        // `consider` : l'insuline réservée (bolus duo ou carré planifié, reste de repas admis) compte dans l'insuline active.
        var real = x
        real.insulinOnBoard += reservedUnits(at: now)

        var outcome: Outcome?
        // `stepAutoMeal` : le repas automatique en cours gère seul la montée, aucune correction pendant ce temps.
        let mealActive = stepAutoMeal(real, now: now, outcome: &outcome)
        // `handleOffMealRise` : l'alerte hors horaire peut démarrer un épisode prudent.
        handleOffMealRise(alert: decision.alert, input: real, mealActive: mealActive, now: now, outcome: &outcome)
        if mealActive || outcome?.startedMeal == true {
            let o = outcome ?? Outcome(.mealEpisodeActive)
            return record(x, piloted: true, o, decision.glucose)
        }
        // `isQuiet` : silence après une proposition close ou un envoi.
        if isQuiet(at: now) { return record(x, piloted: true, Outcome(.quiet), decision.glucose) }

        // `BolusProposals.correctionToValidate` puis `BolusProposals.proposal` (verrou actif ou alerte de repas : rien).
        let correction = BolusProposals.correctionToValidate(decision: decision, mode: .closed, algorithm: .custom,
                                                             loopCorrection: x.loopCorrectionUnits, trioCorrection: nil)
        var probe = decision
        if config.variant.openMealUnderV4, decision.proposedMealUnits > 0 {
            // Piste 3 : V4 ne retient plus l'ouverture d'un épisode de repas (les autres verrous, si).
            probe.locks.removeAll { $0 == .highIOB }
        }
        guard let proposal = BolusProposals.proposal(from: probe, mode: .closed, simulated: false, correction: correction,
                                                     habitMeal: true) else {
            return record(x, piloted: true, Outcome(.noProposal, cause: Self.noProposalCause(decision, correction: correction ?? 0)),
                          decision.glucose)
        }
        if proposal.kind == .meal {
            let o = startDetectedMeal(proposal, decision: decision, input: real, now: now)
            return record(x, piloted: true, o, decision.glucose)
        }
        let o = considerCorrection(proposal, decision: decision, input: real, now: now)
        return record(x, piloted: true, o, decision.glucose)
    }

    struct Outcome {
        var reason: ReplayReason
        var dose: ReplayDose?
        var detail: String?
        var cause: String?
        var startedMeal = false
        init(_ reason: ReplayReason, dose: ReplayDose? = nil, detail: String? = nil, cause: String? = nil,
             startedMeal: Bool = false) {
            self.reason = reason; self.dose = dose; self.detail = detail; self.cause = cause
            self.startedMeal = startedMeal
        }
    }

    private func record(_ x: GhostInput, piloted: Bool, _ outcome: Outcome, _ glucose: Double?) -> ReplayStep {
        var note: String?
        if let episode = autoMeal, episode.isActive {
            note = "épisode \(episode.offMeal == true ? "hors repas" : (episode.announcedType != nil ? "annoncé" : "habituel")) : "
                + "estimé \(ReplayReport.number(episode.estimatedUnits)) U, envoyé \(ReplayReport.number(episode.sentUnits)) U, "
                + "\(episode.parts) parts, montée \(episode.riseSeen ? "vue" : "non vue")"
        }
        let step = ReplayStep(date: x.date, piloted: piloted, reason: outcome.reason, dose: outcome.dose, glucose: glucose,
                              insulinOnBoard: x.insulinOnBoard, detail: outcome.detail, cause: outcome.cause, episodeNote: note,
                              engineNote: lastEngineNote, mealSignal: lastMealSignal)
        steps.append(step)
        if let dose = outcome.dose { doses.append(dose) }
        return step
    }

    /// Pourquoi `BolusProposals.proposal` ne rend rien, sans valeur ni date.
    private static func noProposalCause(_ decision: GhostDecision, correction: Double) -> String {
        if !decision.locks.isEmpty {
            return "verrous du moteur : " + decision.locks.map(\.rawValue).sorted().joined(separator: ", ")
        }
        if decision.alert != nil { return "alerte de repas en cours" }
        if !(correction > 0) { return "aucune correction demandée par le moteur" }
        return "aucune proposition"
    }

    /// Libellé d'une retenue, sans la glycémie ni l'insuline active que sa phrase cite.
    static func label(_ why: ClosedCorrectionPolicy.Withheld) -> String {
        switch why {
        case .night: return "nuit"
        case .belowThreshold: return "glycémie sous le seuil d'envoi"
        case .glucoseUnknown: return "glycémie inconnue"
        case .predictionUnknown: return "prévision à 30 min absente"
        case .predictionLow: return "prévision à 30 min trop basse"
        case .insulinOnBoardCovers: return "insuline active suffisante (plancher de 110)"
        case .tooSmall: return "dose trop petite"
        case .recentCorrection: return "correction récente (espacement de 15 min)"
        case .modeChanged: return "mode changé"
        case .notPiloted: return "pompe non pilotée"
        case .sensorStale: return "glycémie de plus de 5 min"
        case .insulinLogUnreadable: return "journal d'insuline illisible"
        case .sendInProgress: return "envoi en cours"
        case .reservationExpired: return "réservation expirée"
        case .refused: return "verrou ou plafond"
        }
    }

    // MARK: - Moteur (`GhostConnector.runGhost`)

    /// Décision du vrai moteur. Référence et piste 1 : `GhostEngine.run`, l'appel même de l'application.
    /// Pistes 2 et 3 : le moteur ne lit l'insuline active que pour le verrou V4 (vérifié par un test) ; « V4 levé » se
    /// calcule donc avec le vrai moteur, sur la même entrée dont l'insuline active est ramenée à la limite de V4.
    private func engineDecision(_ x: GhostInput) -> GhostDecision {
        let variant = config.variant
        func run(_ input: GhostInput) -> GhostDecision {
            if let engineForTests { return engineForTests(input) }
            return GhostEngine.decide(input, journal: journal, settings: settings(at: x.date), mode: .live, rules: rules,
                                      dosesKnownToLoop: true)
        }
        guard variant.computedInsulinOnBoardCeiling || variant.openMealUnderV4 else {
            if let engineForTests { return journal.append(engineForTests(x), now: x.date, input: nil, timeZone: x.timeZone) }
            return GhostEngine.run(x, journal: journal, settings: settings(at: x.date), mode: .live, rules: rules,
                                   dosesKnownToLoop: true)
        }
        var decision = run(x)
        if decision.locks.contains(.highIOB), x.insulinOnBoard.isFinite {
            var lifted = x
            lifted.insulinOnBoard = min(x.insulinOnBoard, SafetyLocks.highIOBLimit)
            var without = run(lifted)
            without.insulinOnBoard = x.insulinOnBoard
            let ceiling = ReplayVariant.computedCeiling(glucose: decision.glucose, sensitivity: x.therapy.sensitivity)
            if variant.computedInsulinOnBoardCeiling, x.insulinOnBoard <= ceiling {
                // Piste 2 : sous le plafond calculé, V4 ne bloque plus rien (correction et repas).
                decision = without
            } else if variant.openMealUnderV4 {
                // Piste 3 : seul le volet repas ignore V4 ; la correction reste bloquée.
                decision.episode = without.episode
                decision.alert = without.alert
                decision.proposedMealUnits = without.proposedMealUnits
                decision.detectedMeal = without.detectedMeal
                decision.mealForecast = without.mealForecast
                decision.insufficientHistory = without.insufficientHistory
            }
        }
        return journal.append(decision, now: x.date, input: nil, timeZone: x.timeZone)
    }

    // MARK: - Correction (`BolusProposalCenter.consider`, mode fermé)

    private func considerCorrection(_ proposal: BolusProposal, decision: GhostDecision, input: GhostInput,
                                    now: Date) -> Outcome {
        let predicted30 = ClosedCorrectionPolicy.predicted30(input.predicted, now: decision.date)
        let inMeal = ClosedCorrectionPolicy.inMealWindow(lastMeal: ClosedCorrectionPolicy.lastMeal(input.meals, now: now),
                                                         now: now)
        // Piste 1 : la seconde réduction hors repas change ; tout le reste de `decide` (seuils, espacement, plancher
        // de 110) reste celui de l'application.
        var wanted = proposal.units
        var mealRule = inMeal
        if !inMeal {
            switch config.variant.outsideMeal {
            case .current: break
            case .single: mealRule = true
            case .intermediate(let fraction, let maximum):
                wanted = min(proposal.units * fraction, maximum)
                mealRule = true
            }
        }
        let verdict = ClosedCorrectionPolicy.decide(
            mode: .closed, glucose: decision.glucose, predicted30: predicted30, correction: wanted, inMealWindow: mealRule,
            sensitivity: input.therapy.sensitivity, insulinOnBoard: input.insulinOnBoard,
            lastInjected: lastInjectedCorrection(input, now: now), injectionsReadable: input.injectedBoluses != nil,
            now: now, timeZone: input.timeZone)
        let units: Double
        switch verdict {
        case .suggest(let why): return Outcome(.suggest, detail: why.sentence, cause: Self.label(why))
        case .withheld(let why): return Outcome(.withheld, detail: why.sentence, cause: Self.label(why))
        case .propose: return Outcome(.withheld, cause: "proposition à valider")
        case .send(let automatic): units = automatic
        }
        // `realRefusal(now:units:)` : jugé sur la dose PROPOSÉE. Un refus n'installe aucun silence.
        if let refusal = realRefusal(input, now: now, units: proposal.units, kind: .correction, ignoring: []) {
            return Outcome(refusal.ceiling ? .refusedCeiling : .refusedLocks, cause: refusal.text)
        }
        // Envoi : retirée AVANT l'envoi (`lastAutomaticCorrection`, silence de 15 min), puis relecture.
        lastAutomaticCorrection = now
        quietUntil = now.addingTimeInterval(ClosedCorrectionPolicy.automaticSpacing)
        if let why = preSendRefusal(input, units: units, isCorrection: true, now: now) {
            // `sent(...)` après `.notSent` : une correction qui n'est pas partie ne compte pas pour l'espacement.
            lastAutomaticCorrection = nil
            quietUntil = nil
            return Outcome(.refusedPreSend, cause: why)
        }
        return Outcome(.sent, dose: ReplayDose(date: now, units: units, kind: .correction),
                       detail: "dose proposée \(ReplayReport.number(proposal.units)) U, correction demandée "
                           + "\(ReplayReport.number(wanted)) U, règle \(mealRule ? "de repas" : "hors repas")")
    }

    /// `lastInjectedCorrection` : bolus injectés qui comptent, dernier envoi du centre, bolus en cours.
    private func lastInjectedCorrection(_ input: GhostInput, now: Date) -> Date? {
        var dates = CorrectionPolicy.countedInjections(input.injectedBoluses ?? [], now: now).map { $0.0 }
        if let lastAutomaticCorrection { dates.append(lastAutomaticCorrection) }
        if input.bolusInProgress { dates.append(now) }
        return dates.max()
    }

    private func isQuiet(at now: Date) -> Bool {
        guard let until = quietUntil else { return false }
        return now < until && until.timeIntervalSince(now) <= BolusProposals.quietAfterRefusal
    }

    /// `realRefusal` : verrous de l'entrée rafraîchie (`LiveLocks`), bolus maximum pour un repas, plafond de 25 U sur
    /// 3 h. Le rejeu n'a pas de bolus ni de glycémie arrivés depuis la boucle : l'entrée rafraîchie est celle de la boucle.
    private func realRefusal(_ input: GhostInput, now: Date, units: Double, kind: BolusProposal.Kind,
                             ignoring: Set<SafetyLock>) -> (text: String, ceiling: Bool)? {
        guard let refreshed = LiveLocks.refreshedInput(input, now: now, bolusUnitsSince: 0, glucoseSince: []) else {
            return ("données de Loop trop anciennes ou illisibles", false)
        }
        var ignored = ignoring
        if config.variant.computedInsulinOnBoardCeiling,
           input.insulinOnBoard <= ReplayVariant.computedCeiling(glucose: latestDecisionGlucose,
                                                                 sensitivity: input.therapy.sensitivity) {
            ignored.insert(.highIOB)
        }
        let locks = BolusProposals.blocking(LiveLocks.evaluate(refreshed).locks, for: kind).filter { !ignored.contains($0) }
        if !locks.isEmpty { return ("verrous : " + locks.map(\.rawValue).joined(separator: ", "), false) }
        if kind == .enteredMeal, !(units <= refreshed.therapy.maxBolus) { return ("dose au-dessus du bolus maximal", false) }
        // Total des bolus des 3 dernières heures : ceux que la boucle a lus dans le journal d'insuline de Loop.
        guard let injected = input.injectedBoluses else { return ("bolus récents illisibles", false) }
        let from = now.addingTimeInterval(-BolusCeiling.window)
        let recent = injected.filter { $0.date >= from && $0.units.isFinite }.reduce(0) { $0 + $1.units }
        if BolusCeiling.exceeds(recent: recent, units: units) { return ("plafond de 25 U sur 3 h", true) }
        return nil
    }

    /// Relecture juste avant l'envoi (`v4RegisterAutomaticCorrectionSender`) : plafond par envoi d'une dose
    /// automatique, bolus maximum, bolus en cours à la pompe, puis `AutoSendRecheck` (mode, pompe, nuit, capteur).
    private func preSendRefusal(_ input: GhostInput, units: Double, isCorrection: Bool, now: Date) -> String? {
        // Les textes rendus ici ne citent aucune valeur : ils servent de cause dans le résumé.
        if MealAutomaticPolicy.exceedsSingleSend(units: units, indicated: false) { return "plus de 5 U par envoi" }
        if !(units <= input.therapy.maxBolus) { return "au-dessus du bolus maximal" }
        if input.bolusInProgress { return "un bolus est déjà en cours à la pompe" }
        let at = now.addingTimeInterval(config.sendDelay)
        let last = input.glucose.filter { $0.date <= at && $0.mgdl.isFinite }.map(\.date).max()
        return AutoSendRecheck.refusal(mode: .closed, isCorrection: isCorrection, pumpPiloted: true,
                                       glucoseAge: last.map { at.timeIntervalSince($0) }, now: at,
                                       timeZone: input.timeZone).map { "relecture avant envoi : " + Self.label($0) }
    }

    // MARK: - Repas automatique (`BolusProposalCenter+AutoMeal.swift`)

    /// `consider`, proposition de repas en mode fermé : même plan prudent qu'une montée hors repas
    /// (`OffMealRise.guardedUnits`), puis `startAutoMeal(offMeal: true)`.
    private func startDetectedMeal(_ proposal: BolusProposal, decision: GhostDecision, input: GhostInput,
                                   now: Date) -> Outcome {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = input.timeZone
        let hour = calendar.component(.hour, from: now)
        let moment: MealMoment = hour < 11 ? .breakfast : (hour < 17 ? .lunch : .dinner)
        let habits = hour < 11
            ? MealHabits.habits(meals: input.meals, glucose: input.glucose, now: now, timeZone: input.timeZone) : []
        switch OffMealRise.guardedUnits(estimate: proposal.units, glucose: decision.glucose, target: input.therapy.target,
                                        sensitivity: input.therapy.sensitivity, insulinOnBoard: input.insulinOnBoard,
                                        now: now, timeZone: input.timeZone, habits: habits) {
        case .success(let units):
            return startAutoMeal(units: units, moment: moment, input: input, now: now)
        case .failure(let refusal):
            return Outcome(.mealRefused, detail: refusal.reason, cause: "plan prudent du repas refusé")
        }
    }

    /// `handleOffMealRise` : alerte « montée hors des heures habituelles » ; en fermée, `OffMealRise.decide`.
    func handleOffMealRise(alert: MealAlert?, input: GhostInput, mealActive: Bool, now: Date,
                                   outcome: inout Outcome?) {
        guard alert == .unusualTime else { return }
        let spacing: TimeInterval = 90 * 60   // `AnnouncedMeal.snackQuestionSpacing`, relu par `OffMealRise.decide`
        let lastAnnounced = config.announcements.filter { $0 <= now && $0 >= now.addingTimeInterval(-spacing) }.max()
        let habits = MealHabits.habits(meals: input.meals, glucose: input.glucose, now: now, timeZone: input.timeZone)
        let action = OffMealRise.decide(alert: alert, mode: .closed, now: now, timeZone: input.timeZone,
                                        autoMealActive: mealActive || autoMeal?.isActive == true,
                                        lastAsked: snackAskedAt, lastAnnounced: lastAnnounced, habits: habits,
                                        carbRatio: input.therapy.carbRatio, glucose: latestGlucose(input),
                                        target: input.therapy.target, sensitivity: input.therapy.sensitivity,
                                        insulinOnBoard: input.insulinOnBoard)
        switch OffMealRise.routed(action, algorithm: .custom) {
        case .nothing, .askSnack: return
        case .startMeal(let plan):
            snackAskedAt = now
            var started = startAutoMeal(units: plan.units, moment: plan.moment, input: input, now: now)
            started.startedMeal = autoMeal?.isActive == true
            outcome = started
        case .cannotStart(let why):
            snackAskedAt = now
            if outcome == nil { outcome = Outcome(.mealRefused, detail: why, cause: "montée hors horaire : départ impossible") }
        }
    }

    /// `latestGlucoseForMeals` : glycémie de la dernière décision, sinon la dernière mesure.
    private func latestGlucose(_ input: GhostInput) -> Double? {
        let value = latestDecisionGlucose ?? input.glucose.max(by: { $0.date < $1.date })?.mgdl
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    /// `startAutoMeal` (mode fermé, départ détecté : `offMeal`).
    func startAutoMeal(units: Double, moment: MealMoment, input: GhostInput, now: Date) -> Outcome {
        if autoMeal?.isActive == true { return Outcome(.mealRefused, cause: "un repas automatique est déjà en cours") }
        // `habitualMealBlocked` : repas déjà annoncé par « Je mange » depuis moins de 3 h.
        let block: TimeInterval = 3 * 3600   // `AnnouncedMeal.habitualMealBlock`
        // Seules les annonces déjà faites à cette boucle comptent : une annonce postérieure n'existait pas encore.
        if config.announcements.contains(where: { $0 <= now && now.timeIntervalSince($0) < block }) {
            return Outcome(.mealRefused, cause: "repas déjà annoncé par « Je mange »")
        }
        // Bolus des 90 dernières minutes (`liveReader`) : ceux de l'entrée de la boucle ; illisibles : aucun départ.
        let from = now.addingTimeInterval(-AutoMealDosing.recentWindow)
        let recent = input.injectedBoluses.map { $0.filter { $0.date >= from }.reduce(0) { $0 + $1.units } }
        let lastMeal = ClosedCorrectionPolicy.lastMeal(input.meals, now: now)
        guard AutoMealDosing.canStart(mode: .closed, pumpPiloted: true, now: now, timeZone: input.timeZone, estimate: units,
                                      recentBolusUnits: recent, lastMeal: lastMeal),
              let glucose = latestGlucose(input) else {
            return Outcome(.mealRefused, cause: "démarrage impossible (bolus ou repas récent, nuit, estimation)")
        }
        guard let cap = AutoMealCeiling.cap(maxBolus: input.therapy.maxBolus) else {
            return Outcome(.mealRefused, cause: "bolus maximum illisible")
        }
        let estimate = AutoMealDosing.roundDown(min(units, cap))
        var episode = AutoMealEpisode(moment: moment, mealTime: now, start: now, estimatedUnits: estimate,
                                      baselineGlucose: glucose)
        episode.offMeal = true
        episode.startInsulinOnBoard = input.insulinOnBoard
        autoMeal = episode
        let first = AutoMealDosing.firstPart(estimate: estimate, glucose: glucose, sensitivity: input.therapy.sensitivity,
                                             insulinOnBoard: input.insulinOnBoard)
        guard first > 0 else { return Outcome(.mealStarted, startedMeal: true) }
        var sent = autoMealSend(first, input: input, now: now)
        sent.startedMeal = true
        if sent.dose == nil, sent.reason == .mealPartRefused { sent.reason = .mealStarted }
        return sent
    }

    /// `stepAutoMeal`. Vrai tant que le repas automatique est en cours.
    private func stepAutoMeal(_ input: GhostInput, now: Date, outcome: inout Outcome?) -> Bool {
        guard let episode = autoMeal, episode.isActive else { return false }
        // Saisie détaillée : `enteredMealTakeover` puis `AutoMealDosing.takeOverEntered`.
        switch enteredMealTakeover(episode: episode, input: input, now: now) {
        case .none: break
        case .retarget(var revised):
            revised.enteredCarbsSum = AutoMealDosing.enteredSum(revised, meals: input.meals)
            autoMeal = revised
        case .stop(let reason, _):
            endAutoMeal(reason, now: now)
            return false
        }
        // Bolus fait par l'utilisateur depuis le départ (60 s avant) : les bolus non automatiques des entrées, plus
        // ce que le rejeu a lui-même envoyé (les envois réels de Loop sont remplacés par ceux du rejeu).
        guard var current = autoMeal else { return false }
        let since = current.start.addingTimeInterval(-60)
        let user = (input.injectedBoluses ?? []).filter { !$0.automatic && $0.date >= since && $0.units.isFinite }
            .reduce(0) { $0 + $1.units }
        let own = doses.filter { $0.date >= since }.reduce(0) { $0 + $1.units }
        let decided = userDosesOutsideEpisode.filter { $0.date >= since }.reduce(0) { $0 + $1.units }
        if AutoMealDosing.userBolused(given: user + own + decided, episode: current) {
            endAutoMeal(.userBolus, now: now)
            return false
        }
        if !current.riseSeen, AutoMealDosing.riseSinceStart(current, glucose: input.glucose, now: now) {
            current.riseSeen = true
            autoMeal = current
        }
        switch AutoMealDosing.next(current, glucose: input.glucose, now: now, timeZone: input.timeZone) {
        case .wait: outcome = Outcome(.mealWaiting)
        case .send(let units): outcome = autoMealSend(units, input: input, now: now)
        case .end(let reason): endAutoMeal(reason, now: now)
        }
        return autoMeal?.isActive == true
    }

    /// Doses décidées par l'utilisateur et envoyées par Loop HORS du compte de l'épisode (repas saisi, proposition
    /// validée à la main). Le journal d'insuline les marque « automatiques » comme les parts : elles sont donc
    /// comptées ici, pour `userBolused`, à partir du journal des actions.
    private var userDosesOutsideEpisode: [(date: Date, units: Double)] = []

    /// `BolusProposalCenter.enteredMealTakeover` : saisies déjà intégrées écartées, prévision minimale sans glucides.
    private func enteredMealTakeover(episode: AutoMealEpisode, input: GhostInput, now: Date) -> EnteredMealTakeover {
        let integrated = Set(episode.enteredMealDates ?? [])
        let meals = input.meals.filter {
            !integrated.contains($0.date) || AutoMealDosing.enteredKey($0) == episode.enteredMealID
        }
        let horizon = now.addingTimeInterval(4 * 3600)   // `AnnouncedMeal.notEatenHorizon`
        let values = [input.predictedInsulinOnly, input.customPredictedInsulinOnly ?? []]
            .flatMap { $0 }.filter { $0.date >= now && $0.date <= horizon }.map(\.mgdl)
        return AutoMealDosing.takeOverEntered(
            episode: episode, meals: meals, carbRatio: input.therapy.carbRatio, minimumForecast: values.min(),
            maxBolus: input.therapy.maxBolus, now: now,
            pricing: EnteredMealPricing(target: input.therapy.target, sensitivity: input.therapy.sensitivity,
                                        currentInsulinOnBoard: input.insulinOnBoard))
    }

    /// `autoMealSend` en mode fermé : `mealAutomaticRefusal` (nuit, 5 U par envoi, insuline active), `realRefusal`,
    /// relecture, puis silence de 30 min. Un refus ne ferme pas l'épisode : il est retenté aux boucles suivantes.
    private func autoMealSend(_ units: Double, input: GhostInput, now: Date) -> Outcome {
        guard let episode = autoMeal, episode.isActive else { return Outcome(.mealPartRefused) }
        // Piste 3 : un épisode parti hors repas n'est plus retenu par les 8 U de V4 (les 18 U du repas restent).
        let offMeal = episode.offMeal == true && !config.variant.openMealUnderV4
        var limit = offMeal ? AutoMealDosing.generalInsulinOnBoardLimit : AutoMealDosing.mealInsulinOnBoardLimit
        if offMeal, config.variant.computedInsulinOnBoardCeiling {
            // Piste 2 : cette limite générale EST celle de V4 (`SafetyLocks.highIOBLimit`) ; elle suit le plafond calculé.
            limit = ReplayVariant.computedCeiling(glucose: latestDecisionGlucose, sensitivity: input.therapy.sensitivity)
        }
        if let why = MealAutomaticPolicy.refusal(mode: .closed, units: units, insulinOnBoard: input.insulinOnBoard,
                                                 now: now, timeZone: input.timeZone, insulinOnBoardLimit: limit) {
            return Outcome(.mealPartRefused, detail: why, cause: "règle du repas automatique (nuit, 5 U par envoi, insuline active)")
        }
        let ignored = UserDoseGate.ignoredLocks(userDecision: false, episodePart: true, offMeal: offMeal)
        if let refusal = realRefusal(input, now: now, units: units, kind: .enteredMeal, ignoring: ignored) {
            return Outcome(.mealPartRefused, cause: refusal.text)
        }
        if let why = preSendRefusal(input, units: units, isCorrection: false, now: now) {
            // `sent(...)` après `.notSent` : la part non partie est retirée de `sentUnits` (jamais comptée ici).
            return Outcome(.mealPartRefused, cause: why)
        }
        quietUntil = now.addingTimeInterval(BolusProposals.quietAfterRefusal)
        autoMeal?.sentUnits += units
        autoMeal?.lastSend = now
        autoMeal?.lastSendGlucose = latestDecisionGlucose
        autoMeal?.parts += 1
        return Outcome(.sent, dose: ReplayDose(date: now, units: units, kind: .mealPart))
    }

    /// `endAutoMeal`.
    private func endAutoMeal(_ reason: AutoMealDosing.EndReason, now: Date) {
        guard var episode = autoMeal, episode.isActive else { return }
        episode.ended = now
        episode.endReason = reason
        autoMeal = episode
        episodes.append(episode)
    }

    // MARK: - Gestes de l'utilisateur (journaux)

    private func reservedUnits(at now: Date) -> Double {
        reservations.filter { $0.from <= now && now < $0.to && $0.units.isFinite }.reduce(0) { $0 + $1.units }
    }

    private func applyEvents(upTo now: Date, input: GhostInput) {
        while let event = waitingEvents.first, event.date <= now {
            waitingEvents.removeFirst()
            switch event {
            case .announcedMeal(let start):
                // `startAnnouncedMeal` : l'épisode annoncé reprend le repas automatique en cours.
                if autoMeal?.isActive == true { endAutoMeal(.mealEntered, now: start.date) }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = input.timeZone
                let hour = calendar.component(.hour, from: start.date)
                let moment: MealMoment = hour < 11 ? .breakfast : (hour < 17 ? .lunch : .dinner)
                let baseline = start.baselineGlucose ?? latestGlucose(input) ?? .nan
                var episode = AutoMealEpisode(moment: moment, mealTime: start.date, start: start.date,
                                              estimatedUnits: start.estimatedUnits, baselineGlucose: baseline)
                episode.announcedType = start.type ?? .usual
                episode.sentUnits = start.sentFirst + start.alreadySent
                episode.takenOverUnits = start.alreadySent > 0 ? start.alreadySent : nil
                episode.parts = start.sentFirst > 0 ? 1 : 0
                episode.window = start.window
                episode.startInsulinOnBoard = input.insulinOnBoard
                autoMeal = episode
            case .userStopped(let date):
                if autoMeal?.isActive == true { endAutoMeal(.userStopped, now: date) }
            case .userDose(let date, let units, let inEpisode):
                quietUntil = date.addingTimeInterval(BolusProposals.quietAfterRefusal)
                guard units.isFinite, units > 0 else { break }
                if inEpisode, autoMeal?.isActive == true {
                    autoMeal?.sentUnits += units
                    autoMeal?.lastSend = date
                    autoMeal?.parts += 1
                } else {
                    userDosesOutsideEpisode.append((date, units))
                }
            case .closedProposal(let date):
                quietUntil = date.addingTimeInterval(BolusProposals.quietAfterRefusal)
            case .snackAsked(let date):
                // `handleOffMealRise`, `.askSnack` : la question posée hors boucle fermée retient 90 min la suivante.
                snackAskedAt = date
            case .reservation(let from, let to, let units):
                reservations.append((from, to, units))
            }
        }
    }
}
