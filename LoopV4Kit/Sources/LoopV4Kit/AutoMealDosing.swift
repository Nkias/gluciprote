//
//  AutoMealDosing.swift
//  LoopV4Kit
//
//  Boucle fermée : dose de repas envoyée par Loop lui-même, en plusieurs fois (protocole validé en conception le
//  29/11/2026). Logique pure : rien ici ne commande la pompe.
//
//  - Semi-fermée : exactement le même déroulé, mais chaque envoi est une proposition à valider.
//  - « Je ne mange pas / plus tard » arrête ; « Je vais manger » envoie alors le reste de la dose estimée.
//  - Départ, à l'heure de l'alerte de repas : Fermée ou semi-fermée, pompe pilotée par Loop, 6 h – minuit, aucun bolus de 2 U ou
//    plus dans les 90 min, aucun repas saisi dans les 90 min, dose estimée par Gluciprote > 0.
//  - 1re partie : 40 % de la dose estimée, au plus ce qui ne peut pas faire descendre sous 100 mg/dL même sans
//    manger ((glycémie − 100) ÷ sensibilité − insuline active), au plus 5 U. Peut valoir 0 : on attend la montée.
//  - Suite : seulement quand la glycémie monte (+15 mg/dL depuis le départ, ou pente > 1 mg/dL/min sur 15 min),
//    5 U au plus par envoi, 15 min au moins entre deux envois, jamais plus que la dose estimée au total.
//  - Arrêt : dose complète ; aucune montée dans l'heure (alerte « as-tu mangé ? ») ; 2 h écoulées ; et, côté Loop :
//    repas saisi, bolus fait par l'utilisateur, « Je ne mange pas / plus tard ».
//  Les verrous de sécurité, le plafond de 25 U sur 3 h et le verrou d'insuline active porté à 18 U (pendant le seul
//  repas automatique, décision de conception) sont vérifiés par Loop avant chaque envoi.
//

import Foundation

/// Un repas automatique en cours ou terminé.
public struct AutoMealEpisode: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var moment: MealMoment
    /// Heure habituelle du repas.
    public var mealTime: Date
    /// Départ (alerte de repas).
    public var start: Date
    /// Dose estimée par Gluciprote pour le repas habituel.
    public var estimatedUnits: Double
    /// Glycémie au départ : repère de la montée.
    public var baselineGlucose: Double
    /// Unités envoyées (confirmées ou peut-être injectées).
    public var sentUnits: Double
    public var lastSend: Date?
    /// Envois faits (ou proposés et validés).
    public var parts: Int
    /// Une montée a été vue : plus d'arrêt « aucune montée ».
    public var riseSeen: Bool
    public var ended: Date?
    public var endReason: AutoMealDosing.EndReason?
    /// « Je mange » (05/12/2026) : type annoncé ; nil pour un repas automatique sans annonce (et les anciens fichiers).
    public var announcedType: AnnouncedMealType?
    /// Glucides enregistrés dans Loop par l'annonce (syncIdentifier), supprimés par « Je ne mange pas / plus tard ».
    public var carbEntryID: UUID?
    /// Fenêtre propre à l'épisode (3 h pour restaurant et fast-food) ; nil : `AutoMealDosing.window` (2 h).
    public var window: TimeInterval?
    /// Relecture finale (05/12/2026) : unités d'un repas automatique repris par « Je mange », comptées dans `sentUnits`
    /// mais envoyées AVANT le départ de cet épisode (donc absentes des bolus lus depuis le départ). nil : aucune reprise.
    public var takenOverUnits: Double?
    /// R8a, 06/12/2026 : dernière saisie reprise, origine des deux délais renouvelés.
    public var lastEntryAt: Date?
    public var enteredMealDates: [Date]?
    public var enteredCarbIDs: [UUID]?
    /// Total confirmé par la pompe, distinct du total prudent incluant les envois incertains.
    public var deliveredUnits: Double?
    /// R10, 06/12/2026 : départ hors repas (montée ou repas détecté, fermée). Verrou d'insuline active général (8 U), aucune
    /// montée « de pente » : seule une montée de 15 mg/dL compte, et il en faut une nouvelle pour chaque part.
    /// Un rappel horaire ne doit pas être repris en automatique par Loop ou Trio.
    public var habitualReminder: Bool?
    public var offMeal: Bool?
    /// Glycémie au moment du dernier envoi : repère de la nouvelle montée exigée pour la part suivante (hors repas).
    public var lastSendGlucose: Double?
    /// R10 : reste de la saisie au-delà du plafond d'épisode, jamais envoyé seul : à valider avec Face ID (écran Bolus).
    public var surplusUnits: Double?
    /// v98 (partie 6) : dose habituelle de départ, avant « Repas plus gros / plus petit » ; nil : jamais changée.
    public var habitualUnits: Double?
    /// v98 : date de l'entrée du journal « Je mange » (`announcedAt`) ; nil sans annonce (aucune mise à jour du journal).
    public var journalDate: Date?
    /// v98 : saisie détaillée reprise par l'épisode (identifiant du repas de Gluciprote, ou sa date à défaut) et ses glucides.
    public var enteredMealID: String?
    public var enteredCarbs: Double?
    /// Point 59 : insuline active hors repas au début de l'épisode (L3-T2). nil : épisode ouvert avant la mise à jour.
    public var startInsulinOnBoard: Double?
    /// Point 59 : somme des glucides des vraies saisies reprises par l'épisode ; nil : aucune (ou valeur inconnue).
    public var enteredCarbsSum: Double?
    /// repas déjà saisis avant la reprise par « Je mange » (dates et identifiants). Leurs glucides sont relus
    /// dans Loop au calcul (`AutoMealDosing.carriedCarbs`) : supprimés ou modifiés, ils sont suivis.
    public var carriedMealDates: [Date]?
    public var carriedMealKeys: [String]?
    /// Glycémie du vrai début du repas repris, base du point 59 ; `baselineGlucose` reste le repère de la montée.
    public var entryStartGlucose: Double?
    /// épisode « Je mange » clos « dose complète » puis rouvert pour reprendre la vraie saisie (heure de la
    /// réouverture). nil : jamais rouvert.
    public var reopenedForEntryAt: Date?
    /// (V104) Calcul du repas habituel ou du « Je mange », pour « Repas plus gros / plus petit » sur les glucides ;
    /// nil : glucides inconnus (et les fichiers de la V103).
    public var habitualBasis: MealTimeDose.Basis?
    public var announcedBasis: AnnouncedMealBasis?

    public init(id: UUID = UUID(), moment: MealMoment, mealTime: Date, start: Date, estimatedUnits: Double,
                baselineGlucose: Double) {
        self.id = id
        self.moment = moment
        self.mealTime = mealTime
        self.start = start
        self.estimatedUnits = estimatedUnits
        self.baselineGlucose = baselineGlucose
        self.sentUnits = 0
        self.deliveredUnits = 0
        self.lastSend = nil
        self.parts = 0
        self.riseSeen = false
        self.ended = nil
        self.endReason = nil
    }

    public var isActive: Bool { ended == nil }
    public var remainingUnits: Double { max(0, estimatedUnits - sentUnits) }

    /// (V104) Une vraie saisie a été reprise : le total suit ses glucides, la taille ne change plus.
    public var hasEnteredMeal: Bool { enteredMealID != nil || !(enteredCarbIDs ?? []).isEmpty }
    /// Glucides du repas avant « Plus » ou « Moins » ; nil : inconnus.
    public var usualCarbs: Double? { habitualBasis?.carbs ?? announcedBasis?.carbs }

    /// « Repas plus gros / plus petit » : glucides multipliés quand ils sont connus, sinon la dose (calcul de la V103).
    public func resized(_ choice: MealTimeDose.Choice, maxBolus: Double?) -> MealTimeDose.Scaled? {
        if let habitualBasis { return MealTimeDose.scaled(basis: habitualBasis, choice: choice, maxBolus: maxBolus, mode: .closed) }
        if let announcedBasis { return announcedBasis.scaled(choice: choice, maxBolus: maxBolus) }
        return MealTimeDose.scaled(base: habitualUnits ?? estimatedUnits, choice: choice, maxBolus: maxBolus, mode: .closed)
    }
}

/// Réglages nécessaires au calcul du point 59 depuis le chemin de reprise.
public struct EnteredMealPricing: Equatable, Sendable {
    public var target: Double
    public var sensitivity: Double
    public var currentInsulinOnBoard: Double?
    public init(target: Double, sensitivity: Double, currentInsulinOnBoard: Double?) {
        self.target = target
        self.sensitivity = sensitivity
        self.currentInsulinOnBoard = currentInsulinOnBoard
    }
}

/// v98 : ce que la saisie détaillée change à un repas automatique en cours.
public enum EnteredMealTakeover: Equatable {
    case none
    /// Total recalculé sur les glucides saisis (jamais un envoi immédiat : la suite part à la montée).
    case retarget(AutoMealEpisode)
    /// L'épisode s'arrête ; `warnHypo` : la prévision passe sous 70, conseil de sucre.
    case stop(AutoMealDosing.EndReason, warnHypo: Bool)
}

public enum AutoMealDosing {
    /// Clé stable d'une saisie : son identifiant, ou sa date quand l'ancien format n'en a pas.
    public static func enteredKey(_ meal: MealRecord) -> String {
        meal.id ?? String(meal.date.timeIntervalSince1970)
    }

    /// Glucides saisis avant la reprise par « Je mange », encore présents dans Loop : le total du repas les couvre aussi.
    public static func carriedCarbs(_ episode: AutoMealEpisode, meals: [MealRecord]) -> Double {
        meals.filter { isCarried($0, by: episode) && $0.carbs.isFinite && $0.carbs > 0 }.reduce(0) { $0 + $1.carbs }
    }

    /// Somme des vraies saisies de l'épisode après la reprise du repas `revised.enteredMealID`, relue dans les repas de Loop :
    /// chaque repas compte une seule fois, quel que soit l'ordre entre la boucle et `incorporateEnteredMeal`.
    public static func enteredSum(_ revised: AutoMealEpisode, meals: [MealRecord]) -> Double? {
        let ids = Set((revised.enteredCarbIDs ?? []).map { $0.uuidString.lowercased() })
        let dates = Set(revised.enteredMealDates ?? [])
        let sum = meals.filter { meal in
            !isCarried(meal, by: revised) && meal.carbs.isFinite && meal.carbs > 0
                && (enteredKey(meal) == revised.enteredMealID || dates.contains(meal.date)
                    || meal.id.map { ids.contains($0.lowercased()) } == true)
        }.reduce(0) { $0 + $1.carbs }
        return sum > 0 ? sum : revised.enteredCarbs
    }

    /// Glucides de l'épisode après l'intégration d'une saisie ; déjà reprise par une boucle : pas ajoutée une seconde fois.
    public static func enteredSum(_ episode: AutoMealEpisode, adding carbs: Double, carbEntryID: UUID, mealDate: Date) -> Double {
        let known = episode.enteredCarbsSum ?? 0
        let taken = episode.enteredMealID.map {
            $0.lowercased() == carbEntryID.uuidString.lowercased() || $0 == String(mealDate.timeIntervalSince1970)
        } ?? false
        return taken && known > 0 ? known : known + carbs
    }

    static func isCarried(_ meal: MealRecord, by episode: AutoMealEpisode) -> Bool {
        (episode.carriedMealDates ?? []).contains(meal.date) || (episode.carriedMealKeys ?? []).contains(enteredKey(meal))
    }

    /// v98 : la saisie détaillée reprend l'épisode (total = glucides ÷ ratio, borné par `AutoMealCeiling.cap(maxBolus:)` ; l'excédent va dans `surplusUnits`, jamais envoyé seul).
    /// Bolus maximum illisible : refus (`.none`, rien de plus n'est envoyé).
    /// Repas retenu : le plus récent daté après `start − 60 s`, hors celui de l'annonce « Je mange ». Un repas modifié
    /// recalcule le total ; supprimé ou plus petit que le déjà envoyé : arrêt. `minimumForecast` illisible : conseil de
    /// sucre (dans le doute, comme « Je n'ai pas mangé »).
    public static func takeOverEntered(episode: AutoMealEpisode, meals: [MealRecord], carbRatio: Double,
                                       minimumForecast: Double?, maxBolus: Double?, now: Date,
                                       pricing: EnteredMealPricing? = nil) -> EnteredMealTakeover {
        guard episode.isActive else { return .none }
        let warn = minimumForecast.map { $0 < 70 } ?? true
        let candidate = meals
            .filter { $0.date <= now.addingTimeInterval(60) && $0.date > episode.start.addingTimeInterval(-60)
                && !AnnouncedMeal.ignoresMeal($0.date, episode: episode) && !isCarried($0, by: episode) }
            .max { $0.date < $1.date }
        guard let meal = candidate else {
            if let known = episode.enteredMealID, !meals.contains(where: { enteredKey($0) == known }) {
                return .stop(.mealRemoved, warnHypo: warn)
            }
            return .none
        }
        guard carbRatio.isFinite, carbRatio > 0, meal.carbs.isFinite, meal.carbs >= 0 else { return .none }
        let key = enteredKey(meal)
        if episode.enteredMealID == key, let known = episode.enteredCarbs, abs(known - meal.carbs) < 0.001 { return .none }
        // Point 59 : avec les réglages (`pricing`), le total passe par `EnteredMealRemainderPolicy` (correction et insuline
        // active du début de l'épisode). Sans eux (anciens appels), glucides ÷ ratio comme avant.
        let carbs = meal.carbs + carriedCarbs(episode, meals: meals)
        var total = carbs / carbRatio
        if let pricing {
            let result = EnteredMealRemainderPolicy.compute(
                carbs: carbs, carbRatio: carbRatio, startGlucose: episode.entryStartGlucose ?? episode.baselineGlucose,
                target: pricing.target,
                sensitivity: pricing.sensitivity, startInsulinOnBoard: episode.startInsulinOnBoard,
                currentInsulinOnBoard: pricing.currentInsulinOnBoard, alreadySent: episode.sentUnits,
                forecastMinimum: nil, maxBolus: maxBolus)
            // Réglages ou insuline active illisibles : rien ne change (aucune insuline de plus).
            guard result.reductionReason == nil || result.usedMissingStartValues else { return .none }
            total = result.total
        }
        guard let split = AutoMealCeiling.split(total: total, maxBolus: maxBolus) else { return .none }
        if split.capped - episode.sentUnits <= 0 { return .stop(.enteredSmaller, warnHypo: warn) }
        var revised = episode
        revised.estimatedUnits = split.capped
        revised.surplusUnits = split.surplus > 0 ? split.surplus : nil
        revised.enteredMealID = key
        revised.enteredCarbs = meal.carbs
        return .retarget(revised)
    }

    /// un « Je mange » dont toute la dose part d'un coup (repas habituel) se clôt « dose
    /// complète » dès la boucle suivante. La vraie saisie faite ensuite ne pouvait plus reprendre l'épisode (règle
    /// précédente) : ses glucides s'ajoutaient à l'estimation de l'annonce (repas compté deux fois) et une dose de second
    /// repas était proposée. Pendant 3 h après le départ (décision de conception), la première vraie saisie
    /// rouvre l'épisode pour qu'elle remplace l'estimation et que le déjà parti soit déduit.
    public static let entryReopenWindow: TimeInterval = 3 * 3600
    /// Épisode rouvert sans saisie reprise dans ce délai : il se clôt à nouveau, sans nouvelle notification.
    public static let entryReopenHold: TimeInterval = 5 * 60

    /// L'épisode clos peut-il être rouvert par une vraie saisie ? Seulement « Je mange », clos « dose complète » ou coupé
    /// par la nuit, avec son estimation de glucides encore dans Loop, aucune saisie reprise, moins de 3 h après le départ.
    /// La nuit aussi (décision de conception) : une saisie est une décision de l'utilisateur (point 60), et la refuser ajoutait
    /// ses glucides à l'estimation. Rouvrir n'envoie rien ; les parts automatiques restent bloquées la nuit (`next`).
    public static func reopensForEntry(_ episode: AutoMealEpisode, now: Date, timeZone: TimeZone = .current) -> Bool {
        let cutByNight = episode.endReason == .windowOver
            && episode.ended.map { NightWindow.contains($0, timeZone: timeZone) } == true
        guard !episode.isActive, episode.endReason == .complete || cutByNight, episode.announcedType != nil, episode.offMeal != true,
              episode.carbEntryID != nil, (episode.enteredCarbIDs ?? []).isEmpty, episode.enteredMealID == nil else {
            return false
        }
        let elapsed = now.timeIntervalSince(episode.start)
        return elapsed >= 0 && elapsed < entryReopenWindow
    }

    /// Épisode rouvert pour la saisie : actif à nouveau, rien d'autre ne change (déjà parti, estimation, verrous).
    public static func reopenedForEntry(_ episode: AutoMealEpisode, now: Date) -> AutoMealEpisode {
        var result = episode
        result.ended = nil
        result.endReason = nil
        result.reopenedForEntryAt = now
        return result
    }

    /// Rouvert, aucune saisie encore reprise, depuis moins de 5 min : l'épisode attend la saisie.
    public static func isHoldingForEntry(_ episode: AutoMealEpisode, now: Date) -> Bool {
        guard let at = episode.reopenedForEntryAt, (episode.enteredCarbIDs ?? []).isEmpty, episode.enteredMealID == nil
        else { return false }
        return now >= at && now.timeIntervalSince(at) < entryReopenHold
    }

    /// Clôture d'un épisode rouvert dont la saisie n'a pas été reprise : silencieuse (la notification « bolus complet »
    /// a déjà été donnée la première fois).
    public static func closesSilentlyAfterReopen(_ episode: AutoMealEpisode) -> Bool {
        episode.reopenedForEntryAt != nil && (episode.enteredCarbIDs ?? []).isEmpty && episode.enteredMealID == nil
    }

    /// R8a, 06/12/2026 : saisie cumulative de l'épisode, dose totale avant déduction du déjà envoyé.
    /// R10 : le total d'épisode est borné à `AutoMealCeiling.cap(maxBolus:)` ; le surplus n'est PAS envoyé seul
    /// (`surplusUnits`, à valider avec Face ID). Plafond illisible : refus.
    public static func incorporating(_ episode: AutoMealEpisode, totalUnits: Double, mealDate: Date,
                                     carbEntryID: UUID, now: Date, maxBolus: Double?) -> AutoMealEpisode? {
        guard episode.isActive, totalUnits.isFinite, totalUnits >= 0,
              !(episode.enteredCarbIDs ?? []).contains(carbEntryID),
              let split = AutoMealCeiling.split(total: totalUnits, maxBolus: maxBolus) else { return nil }
        var result = episode
        result.estimatedUnits = split.capped
        result.surplusUnits = split.surplus > 0 ? split.surplus : nil
        result.lastEntryAt = now
        result.enteredMealDates = (result.enteredMealDates ?? []) + [mealDate]
        result.enteredCarbIDs = (result.enteredCarbIDs ?? []) + [carbEntryID]
        result.riseSeen = false
        return result
    }

    /// Compte seulement les doses confirmées. Un ancien épisode dont le total est inconnu le reste.
    public static func confirmingDelivery(_ episode: AutoMealEpisode, units: Double) -> AutoMealEpisode {
        guard units.isFinite, units > 0 else { return episode }
        var result = episode
        result.deliveredUnits = episode.deliveredUnits.map { $0 + units }
        return result
    }

    public static let firstFraction = 0.4
    /// La 1re partie ne peut pas faire descendre sous ce seuil, même sans manger.
    public static let glucoseFloor = 100.0
    public static let riseDelta = 15.0
    /// mg/dL par minute, sur `slopeMinutes`.
    public static let riseSlope = 1.0
    public static let slopeMinutes = 15.0
    public static let noRiseTimeout: TimeInterval = 3600
    public static let window: TimeInterval = 2 * 3600
    public static let maximumStep = 5.0
    public static let stepSpacing: TimeInterval = 15 * 60
    /// Verrou d'insuline active pendant un repas automatique (au lieu de 8 U).
    public static let mealInsulinOnBoardLimit = 18.0
    /// Verrou d'insuline active général (V4), seul valable pour un départ hors repas (R10) : jamais les 18 U du repas.
    public static let generalInsulinOnBoardLimit = SafetyLocks.highIOBLimit
    /// Un bolus de cette taille dans `recentWindow` : l'utilisateur s'est occupé du repas.
    public static let recentBolusUnits = 2.0
    public static let recentWindow: TimeInterval = 90 * 60
    /// Une mesure plus ancienne ne compte pas pour la montée.
    static let freshGlucose: TimeInterval = 15 * 60
    /// Bolus vus depuis le départ au-delà de ce qu'a envoyé le repas (+ cette marge) : l'utilisateur a fait un bolus.
    public static let userBolusTolerance = 0.1

    public enum EndReason: String, Codable, Sendable {
        case complete, noRise, windowOver, mealEntered, userBolus, userStopped, refused
        /// « Envoyer le reste » touché (04/12/2026) : plus aucun envoi automatique pour ce repas.
        case remainderSent
        /// v98 : la saisie détaillée reprise est plus petite que ce qui est déjà parti, ou supprimée.
        case enteredSmaller, mealRemoved
        /// 5e relecture : envoi du reste sans réponse de la pompe. L'épisode clos ainsi ne redevient JAMAIS proposable.
        case uncertain

        /// Une valeur inconnue (écrite par une version plus récente) est lue comme incertaine : jamais proposable.
        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = EndReason(rawValue: raw) ?? .uncertain
        }

        /// Un épisode clos pour cette raison ne peut plus recevoir de reste.
        public var blocksRemainder: Bool {
            switch self {
            case .mealEntered, .userBolus, .remainderSent, .uncertain, .complete: return true
            default: return false
            }
        }

        /// En clair, pour le journal et les alertes.
        public var label: String {
            switch self {
            case .complete: return "dose complète envoyée"
            case .noRise: return "aucune montée de la glycémie dans l'heure"
            case .windowOver: return "2 h écoulées"
            case .mealEntered: return "repas saisi dans Gluciprote"
            case .userBolus: return "bolus fait par l'utilisateur"
            case .userStopped: return "« Je ne mange pas / plus tard »"
            case .refused: return "envoi impossible"
            case .remainderSent: return "reste envoyé à ta demande"
            case .enteredSmaller: return "repas saisi plus petit que ce qui est déjà parti"
            case .mealRemoved: return "repas saisi supprimé"
            case .uncertain: return "envoi non confirmé, à vérifier à la pompe"
            }
        }
    }

    public enum Step: Equatable, Sendable {
        case wait
        case send(Double)
        case end(EndReason)
    }

    /// Le repas automatique peut-il démarrer ? `recentBolusUnits` : bolus des 90 dernières minutes (nil : illisible,
    /// donc non). `lastMeal` : dernier repas saisi dans Gluciprote.
    public static func canStart(mode: LoopMode, pumpPiloted: Bool, now: Date, timeZone: TimeZone, estimate: Double,
                                recentBolusUnits: Double?, lastMeal: Date?) -> Bool {
        // Fermée : envois automatiques ; semi-fermée : même déroulé, chaque envoi proposé à valider (29/11/2026).
        guard mode != .open, pumpPiloted, !NightWindow.contains(now, timeZone: timeZone) else { return false }
        guard estimate.isFinite, estimate > 0 else { return false }
        guard let recentBolusUnits, recentBolusUnits.isFinite, recentBolusUnits < Self.recentBolusUnits else { return false }
        if let lastMeal, lastMeal <= now.addingTimeInterval(60), now.timeIntervalSince(lastMeal) < recentWindow {
            return false
        }
        return true
    }

    /// 1re partie. 0 si une donnée manque ou si la glycémie ne laisse aucune marge.
    public static func firstPart(estimate: Double, glucose: Double?, sensitivity: Double, insulinOnBoard: Double) -> Double {
        guard estimate.isFinite, estimate > 0, let glucose, glucose.isFinite, sensitivity.isFinite, sensitivity > 0,
              insulinOnBoard.isFinite else { return 0 }
        let room = (glucose - glucoseFloor) / sensitivity - max(0, insulinOnBoard)
        let units = min(estimate * firstFraction, room, maximumStep, estimate)
        return CorrectionPolicy.roundDown(max(0, units))
    }

    /// La glycémie monte-t-elle depuis le départ ? Mesure de moins de 15 min exigée.
    public static func isRising(baseline: Double, glucose: [GlucosePoint], now: Date) -> Bool {
        guard let last = glucose.filter({ $0.date <= now }).max(by: { $0.date < $1.date }),
              now.timeIntervalSince(last.date) <= freshGlucose, last.mgdl.isFinite, baseline.isFinite else { return false }
        if last.mgdl - baseline >= riseDelta { return true }
        if let slope = SafetyLocks.glucoseSlope(glucose, over: slopeMinutes, at: now), slope > riseSlope { return true }
        return false
    }

    /// Montée de 15 mg/dL seulement (sans la pente), depuis `reference`. Mesure de moins de 15 min exigée.
    public static func isRisingByDelta(reference: Double, glucose: [GlucosePoint], now: Date) -> Bool {
        guard let last = glucose.filter({ $0.date <= now }).max(by: { $0.date < $1.date }),
              now.timeIntervalSince(last.date) <= freshGlucose, last.mgdl.isFinite, reference.isFinite else { return false }
        return last.mgdl - reference >= riseDelta
    }

    /// Une montée a-t-elle été vue depuis le départ ? Hors repas : +15 mg/dL depuis la glycémie de départ, jamais la pente
    /// (un épisode démarré en pleine montée ne s'arrêterait sinon jamais sur « aucune montée »).
    public static func riseSinceStart(_ episode: AutoMealEpisode, glucose: [GlucosePoint], now: Date) -> Bool {
        episode.offMeal == true
            ? isRisingByDelta(reference: episode.baselineGlucose, glucose: glucose, now: now)
            : isRising(baseline: episode.baselineGlucose, glucose: glucose, now: now)
    }

    /// Bolus fait par l'utilisateur : `given` (bolus vus depuis départ − 60 s) dépasse ce que le repas a envoyé depuis
    /// son départ. La part reprise d'un repas automatique précédent (`takenOverUnits`) est partie avant le départ : elle
    /// n'est pas dans `given`, elle est donc retirée de `sentUnits` pour la comparaison (sinon un bolus manuel de cette
    /// taille passerait inaperçu). Valeur illisible : toute la part est retirée (dans le doute, l'arrêt est plus facile).
    public static func userBolused(given: Double, episode: AutoMealEpisode) -> Bool {
        let takenOver = episode.takenOverUnits.map { $0.isFinite ? max(0, $0) : episode.sentUnits } ?? 0
        return given > episode.sentUnits - takenOver + userBolusTolerance
    }

    /// Deuxième vague (restaurant, fast-food, entre 2 h et 3 h) : glycémie ≥ 180 ET pente sur 15 min ≥ +0,5 mg/dL/min,
    /// mesure de moins de 15 min exigée.
    public static func isSecondWave(glucose: [GlucosePoint], now: Date) -> Bool {
        guard let last = glucose.filter({ $0.date <= now }).max(by: { $0.date < $1.date }),
              now.timeIntervalSince(last.date) <= freshGlucose, last.mgdl.isFinite,
              last.mgdl >= AnnouncedMeal.secondWaveGlucose,
              let slope = SafetyLocks.glucoseSlope(glucose, over: slopeMinutes, at: now), slope.isFinite else { return false }
        return slope >= AnnouncedMeal.secondWaveSlope
    }

    /// Arrondi au pas de la pompe (0,05 U), vers le bas.
    public static func roundDown(_ value: Double) -> Double { CorrectionPolicy.roundDown(value) }

    /// Étape suivante d'un repas en cours (l'appelant note `riseSeen` quand `isRising` est vrai).
    /// - Parameter timeZone: heure locale de la nuit (0 h – 6 h) : un épisode qui y entre se termine (aucun envoi la nuit,
    ///   plutôt qu'un « envoi retenu » toutes les 30 min jusqu'à la fin de la fenêtre).
    public static func next(_ episode: AutoMealEpisode, glucose: [GlucosePoint], now: Date,
                            timeZone: TimeZone = .current) -> Step {
        guard episode.isActive else { return .wait }
        // Rouvert pour une saisie : l'épisode attend la reprise au lieu de se clore à nouveau aussitôt.
        if isHoldingForEntry(episode, now: now) { return .wait }
        if episode.remainingUnits < CorrectionPolicy.pumpStep { return .end(.complete) }
        let elapsed = now.timeIntervalSince(episode.lastEntryAt ?? episode.start)
        // Sans saisie : fenêtre historique, au plus 3 h. Avec saisie : 2 h depuis la dernière saisie.
        let limit = episode.lastEntryAt == nil ? min(episode.window ?? window, AnnouncedMeal.secondWaveWindow) : window
        if elapsed >= limit || elapsed < -60 { return .end(.windowOver) }
        if NightWindow.contains(now, timeZone: timeZone) { return .end(.windowOver) }
        let rising: Bool
        if episode.offMeal == true {
            // Hors repas : une nouvelle montée de 15 mg/dL depuis le dernier envoi (ou le départ) pour chaque part.
            rising = isRisingByDelta(reference: episode.lastSendGlucose ?? episode.baselineGlucose, glucose: glucose, now: now)
        } else if episode.lastEntryAt == nil, episode.announcedType?.hasSecondWave == true, elapsed >= AnnouncedMeal.secondWaveStart {
            rising = isSecondWave(glucose: glucose, now: now)
        } else {
            rising = isRising(baseline: episode.baselineGlucose, glucose: glucose, now: now)
        }
        if !rising {
            if !episode.riseSeen && elapsed >= noRiseTimeout { return .end(.noRise) }
            return .wait
        }
        if let last = episode.lastSend, now >= last, now.timeIntervalSince(last) < stepSpacing { return .wait }
        let units = CorrectionPolicy.roundDown(min(episode.remainingUnits, maximumStep))
        return units > 0 ? .send(units) : .end(.complete)
    }
}

// MARK: - « Envoyer le reste » (validé en conception)

/// Taille du repas annoncée au moment d'envoyer le reste, par rapport au repas habituel.
public enum AutoMealSize: String, CaseIterable, Identifiable, Sendable {
    case smaller, usual, larger

    public var id: String { rawValue }
    public var factor: Double {
        switch self {
        case .smaller: return 0.7
        case .usual: return 1
        case .larger: return 1.3
        }
    }
    public var label: String {
        switch self {
        case .smaller: return "Plus petit"
        case .usual: return "Habituel"
        case .larger: return "Plus gros"
        }
    }
}

/// Ce qu'il faut savoir pour proposer « Envoyer le reste » d'un repas automatique.
public struct AutoMealRemainderContext: Equatable, Sendable {
    public var moment: MealMoment
    /// Dose estimée du repas habituel.
    public var estimatedUnits: Double
    public var sentUnits: Double
    public var carbRatio: Double
    public var sensitivity: Double
    public var target: Double
    public var glucose: Double?
    public var insulinOnBoard: Double?

    public init(moment: MealMoment, estimatedUnits: Double, sentUnits: Double, carbRatio: Double, sensitivity: Double,
                target: Double, glucose: Double?, insulinOnBoard: Double?) {
        self.moment = moment
        self.estimatedUnits = estimatedUnits
        self.sentUnits = sentUnits
        self.carbRatio = carbRatio
        self.sensitivity = sensitivity
        self.target = target
        self.glucose = glucose
        self.insulinOnBoard = insulinOnBoard
    }
}

/// Dose du reste : le plus petit entre (prévu − déjà envoyé) et le calcul du moment (repas + correction − insuline
/// active), jamais négatif, arrondi au pas de la pompe vers le bas.
public struct AutoMealRemainder: Equatable, Sendable {
    /// Dose du repas : estimée (taille) ou d'après les glucides saisis.
    public var mealUnits: Double
    public var sentUnits: Double
    /// Prévu − déjà envoyé.
    public var planned: Double
    /// Calcul du moment, nil si glycémie ou insuline active inconnues (alors : rien n'est envoyé).
    public var computed: Double?
    public var units: Double

    public static func make(_ context: AutoMealRemainderContext, size: AutoMealSize, carbs: Double?) -> AutoMealRemainder {
        let meal: Double
        if let carbs, carbs.isFinite, carbs > 0, context.carbRatio > 0 {
            meal = carbs / context.carbRatio
        } else {
            meal = context.estimatedUnits * size.factor
        }
        let planned = meal - context.sentUnits
        var computed: Double?
        if let glucose = context.glucose, glucose.isFinite, context.sensitivity > 0,
           let iob = context.insulinOnBoard, iob.isFinite {
            computed = meal + (glucose - context.target) / context.sensitivity - max(0, iob)
        }
        let units = computed.map { CorrectionPolicy.roundDown(max(0, min(planned, $0))) } ?? 0
        return AutoMealRemainder(mealUnits: meal, sentUnits: context.sentUnits, planned: planned, computed: computed, units: units)
    }

    /// « Prévu 7 U − déjà envoyé 1,6 U = 5,4 U ; calcul du moment (glycémie, insuline active) : 5,1 U. »
    public var explanation: String {
        let n: (Double) -> String = { LoopActions.number($0) }
        var text = "Prévu \(n(mealUnits)) U − déjà envoyé \(n(sentUnits)) U = \(n(max(0, planned))) U"
        if let computed {
            text += " ; calcul du moment (glycémie, insuline active) : \(n(max(0, computed))) U"
        } else {
            text += " ; glycémie ou insuline active inconnue : rien n'est envoyé"
        }
        return text + "."
    }
}

/// Repas finalement plus petit que ce qui a été envoyé (validé le 01/12/2026) : insuline en trop et glucides à prévoir.
public enum AutoMealExcess {
    /// Sous ce seuil, rien n'est signalé.
    public static let minimumUnits = 0.3

    /// Insuline en trop : la part négative du calcul (repas + correction − insuline active) ; nil sous le seuil.
    public static func excess(mealUnits: Double, correction: Double, deductedInsulin: Double) -> Double? {
        let raw = mealUnits + correction - deductedInsulin
        guard raw.isFinite, -raw >= minimumUnits else { return nil }
        return -raw
    }

    /// Glucides qui couvrent cette insuline (ratio du moment), arrondis au gramme supérieur.
    public static func carbs(for units: Double, carbRatio: Double) -> Double {
        guard units > 0, carbRatio > 0 else { return 0 }
        return (units * carbRatio).rounded(.up)
    }

    /// Durée de basale à 0 qui retire cette insuline : excès ÷ basale programmée, entre 30 min et 2 h, par 15 min.
    public static func cutMinutes(units: Double, scheduledRate: Double?) -> Int {
        guard let rate = scheduledRate, rate > 0, units > 0 else { return 30 }
        let minutes = units / rate * 60
        let stepped = Int((minutes / 15).rounded(.up)) * 15
        return min(120, max(30, stepped))
    }
}

public extension MealMoment {
    /// « Déjeuner », pour les notifications de Loop.
    var frenchLabel: String {
        switch self {
        case .breakfast: return "Petit-déjeuner"
        case .morningSnack: return "Collation du matin"
        case .lunch: return "Déjeuner"
        case .afternoonSnack: return "Goûter"
        case .dinner: return "Dîner"
        case .eveningSnack: return "Collation du soir"
        }
    }
}

extension AutoMealEpisode {
    /// Les anciennes données sans marqueur ne suffisent jamais à établir une validation.
    public var isScheduleOnly: Bool {
        offMeal != true && announcedType == nil && !hasEnteredMeal &&
            (habitualReminder == true || habitualReminder == nil)
    }
    public var requiresScheduleGuard: Bool { habitualReminder == true || isScheduleOnly }
}

/// Le centre crée un permis par demande automatique. Il est transmis par référence aux rappels asynchrones.
public final class MealStopPermit: @unchecked Sendable {
    public let episode: UUID
    private let lock = NSLock()
    private var waiting = true
    public init(episode: UUID) { self.episode = episode }
    @discardableResult public func stop(episode id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard episode == id, waiting else { return false }
        waiting = false
        return true
    }
    public func finish() { stop(episode: episode) }
    public func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard waiting else { return false }
        waiting = false
        return true
    }
}
