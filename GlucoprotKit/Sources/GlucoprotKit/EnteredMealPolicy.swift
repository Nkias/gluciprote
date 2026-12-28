import Foundation

/// Décisions sans effet de bord, communes à la saisie et au délai annulable.
enum EnteredMealPolicy {
    /// Texte exact de Loop pour une demande déjà admise (BolusProposalCenter.requestEnteredMeal).
    static let alreadyHandledText = "Cette demande de repas a déjà été traitée."

    /// Dose indiquée par l'utilisateur : une valeur saisie dans « Bolus à envoyer » (`doneBolus`), même égale au calcul. Sans saisie
    /// (dose habituelle calculée), le découpage et le recalcul de Loop restent permis. Une dose nulle n'est jamais indiquée.
    static func isUnitsIndicated(typedDose: Double?) -> Bool {
        guard let typedDose, typedDose.isFinite else { return false }
        return typedDose > 0
    }

    /// (V104) Refus de Loop : ce repas a déjà un bolus duo ou carré (`UnsavedMealPlan.refusalText`).
    static func isSplitAlreadyTaken(_ text: String) -> Bool { text.hasPrefix("Ce repas a déjà un bolus en plusieurs envois") }

    /// Point 65 : début du texte d'attente de Loop quand un bolus est en cours (BolusProposalCenter.heldWaitingResponsePrefix,
    /// texte complet « en attente de la fin du bolus de X U, fin estimée vers HH:MM »). Loop répond alors « admis » : glucides envoyés tout de
    /// suite sans dose, repas non marqué « dose annulée ».
    static let heldWaitingMarker = "en attente de la fin du bolus"
    /// 14/12/2026 : attente de la prochaine boucle de Loop (données anciennes), texte de `MealDoseHoldPolicy.freshDataWaitingText`.
    static let freshDataWaitingMarker = "Dose en attente de la prochaine boucle de Loop"
    /// V103 : prévision basse calculée sans le repas, texte de `MealDoseHoldPolicy.mealForecastWaitingText`.
    static let mealForecastWaitingMarker = "Dose en attente de la prévision avec ce repas"
    static func isHeldWaiting(_ text: String) -> Bool {
        [heldWaitingMarker, freshDataWaitingMarker, mealForecastWaitingMarker].contains { text.hasPrefix($0) }
    }

    enum Mode { case closed, semiClosed, open }
    enum Action: Equatable {
        case bolus, countdown(Int), send, cancelled, secondMeal, refused
        case incorporate(Double)
    }
    static func decide(mode: Mode, activeEpisode: Bool, cumulativeNetUnits: Double,
                       alreadySent: Double, elapsed: TimeInterval = 0, cancelled: Bool = false,
                       refusal: String? = nil) -> Action {
        if cancelled { return .cancelled }
        guard mode == .closed else { return .bolus }
        if let refusal {
            let text = refusal.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            return text.contains("repas") && text.contains("30 min") ? .secondMeal : .refused
        }
        if activeEpisode { return .incorporate(max(0, cumulativeNetUnits + alreadySent)) }
        let delay = Double(EnteredMealMessages.countdownSeconds)
        return elapsed >= delay ? .send : .countdown(max(1, Int(ceil(delay - elapsed))))
    }
    /// Boucle fermée : dose du repas saisi (V103, D5), calculée hors de l'écran sur toutes les vraies saisies de l'épisode,
    /// jamais sur les glucides estimés de l'annonce. Aucun plafond ici : Loop borne le total et rend le surplus à valider.
    static func closedLoopAction(carbs: Double, episodeCarbs: [Double], glucose: Double?, settings: Settings, date: Date,
                                 resugar: Bool, insulinOnBoard: Double?, activeEpisode: Bool, alreadySent: Double?) -> Action {
        var settings = settings
        settings.maxBolus = nil
        let cumulative = BolusCalculator.compute(carbs: carbs + episodeCarbs.reduce(0, +), glucose: glucose, settings: settings,
                                                 at: date, resugar: resugar, insulinOnBoard: insulinOnBoard ?? 0,
                                                 insulinUnknown: insulinOnBoard == nil)
        return decide(mode: .closed, activeEpisode: activeEpisode, cumulativeNetUnits: cumulative.total, alreadySent: alreadySent ?? 0)
    }
    static func deliveryText(_ units: Double?, digits: Int) -> String {
        units.map { "\($0.formatted(.number.locale(Locale(identifier: "fr_FR")).precision(.fractionLength(0...digits)))) U" } ?? "inconnu"
    }

    /// R10 : âge maximal d'une demande reprise après un relancement de l'app (même borne que Loop).
    static let resumeLimit: TimeInterval = 90
    enum Resume: Equatable { case resume, expired }
    /// Demande persistée pendant le délai de 12 s : reprise si elle a moins de 90 s, sinon rien ne part.
    static func resume(mealDate: Date, now: Date) -> Resume {
        let age = now.timeIntervalSince(mealDate)
        return age >= -60 && age < resumeLimit ? .resume : .expired
    }
    static let appClosedText = "Aucune insuline envoyée : l'app a été fermée pendant le délai"
    static let notSentToLoopText = "dose annulée, glucides envoyés à Loop"
    /// Texte imposé quand aucune insuline ne part mais que les glucides sont transmis à Loop.
    static let noInsulinCarbsInLoopText = "Aucune insuline envoyée ; glucides enregistrés dans Loop"

    /// Même texte avec le vrai motif de Loop (« Aucune insuline envoyée : <motif> ; glucides enregistrés dans Loop »).
    /// Motif absent : texte générique. Un suffixe « glucides enregistrés dans Loop » déjà présent n'est pas doublé.
    static func noInsulinText(reason: String?) -> String {
        guard var motif = reason else { return noInsulinCarbsInLoopText }
        // (V104) De l'insuline est partie par le duo ou le carré : jamais « Aucune insuline envoyée ».
        if isSplitAlreadyTaken(motif) { return "\(motif) Glucides enregistrés dans Loop." }
        let prefix = "Aucune insuline envoyée"
        if motif.hasPrefix(prefix) { motif.removeFirst(prefix.count) }
        for marker in ["glucides enregistrés", "glucides déjà"] {
            if let cut = motif.range(of: marker, options: .caseInsensitive) { motif = String(motif[..<cut.lowerBound]) }
        }
        motif = motif.trimmingCharacters(in: CharacterSet(charactersIn: " .;:"))
        guard !motif.isEmpty else { return noInsulinCarbsInLoopText }
        return "\(prefix) : \(motif) ; glucides enregistrés dans Loop"
    }

    /// Délai laissé pour répondre à la question « second repas » (5 min).
    static let secondMealAnswerTimeout: TimeInterval = 300
    /// Issue d'une saisie de repas qui n'envoie aucune dose.
    enum NoDoseOutcome: Equatable {
        case refused, cancelled, loopModeChanged, expired
        case secondMealAsked, secondMealNo, secondMealTimeout
    }
    enum CarbsDecision: Equatable { case sendCarbsNow, waitForAnswer(deadline: Date) }
    /// Seule la question « second repas » retient les glucides ; toute autre issue les envoie tout de suite.
    static func carbsDecision(for outcome: NoDoseOutcome, now: Date) -> CarbsDecision {
        outcome == .secondMealAsked ? .waitForAnswer(deadline: now.addingTimeInterval(secondMealAnswerTimeout)) : .sendCarbsNow
    }
    /// Vrai dès que l'échéance est atteinte (bornes : 299 s non, 300 s oui, 301 s oui).
    static func isSecondMealTimedOut(deadline: Date, now: Date) -> Bool { now >= deadline }
    static func refusalText(_ text: String) -> String {
        text.hasPrefix("Aucune insuline envoyée") ? text : "Aucune insuline envoyée : " + text
    }
    static func surplusText(_ units: Double) -> String {
        "Reste \(deliveryText(units, digits: 2)) à valider avec Face ID (écran Bolus)."
    }
}
