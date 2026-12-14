//
//  ClosedCorrectionPolicy.swift
//  LoopV4Kit
//
//  Boucle fermée : que faire d'une correction calculée par Loop (déjà revérifiée : verrous, plafond de 25 U sur 3 h) ?
//  Décision de conception (remplace celle du 30/11 : seuil automatique 210 → 190, plus de proposition) :
//  « en boucle fermée, tout est automatique ».
//  - nuit, 0 h – 6 h (heure locale) : SUGGESTION seulement (rien n'est injecté) ;
//  - de 6 h à minuit : glycémie sous 190 → suggestion ; 190 ou plus → envoi AUTOMATIQUE, si la glycémie prévue dans
//    30 min reste au-dessus de 180. Sinon (prévue ≤ 180 ou inconnue, glycémie inconnue, dose calculée sous 0,05 U,
//    correction déjà partie depuis moins de 15 min) : RIEN n'est envoyé, notification d'information avec la raison ;
//  - dose automatique : dans les 2 h après un repas, la correction entière (5 U au plus) ; hors repas, 40 % de la
//    correction (2 U au plus), 15 min au moins entre deux envois ; jamais de quoi descendre sous 110 même sans manger.
//  Semi-fermée : toujours une proposition à valider (Face ID). Ouverte : rien. Aucun verrou n'est touché ici.
//  R7-bis : l'espacement ne compte que l'insuline réellement injectée (voir `decide`, `lastInjected`).
//

import Foundation

public enum ClosedCorrectionPolicy {
    public enum Tier: Equatable, Sendable {
        /// Notification d'information : rien n'est proposé ni injecté.
        case suggest
        /// Proposition « Valider » / « Refuser » (semi-fermée, ouverte).
        case propose
        /// Bolus de correction envoyé par Loop sans validation.
        case automatic
    }

    /// Fenêtre après un repas.
    public static let mealWindow: TimeInterval = 2 * 3600
    /// Sous ce seuil : suggestion seulement.
    public static let proposeFrom = 190.0
    /// À ce seuil ou au-dessus : correction automatique (190 depuis le 06/12/2026).
    public static let automaticFrom = 190.0
    /// L'envoi automatique exige une glycémie prévue dans 30 min au-dessus de ce seuil.
    public static let predictedAbove = 180.0
    /// Une dose automatique ne peut pas faire descendre sous ce seuil, même sans manger.
    public static let floor = 110.0
    public static let mealMaximum = 5.0
    public static let outsideMealFraction = 0.4
    public static let outsideMealMaximum = 2.0
    /// Délai minimal entre deux corrections automatiques.
    public static let automaticSpacing: TimeInterval = 15 * 60

    /// Pourquoi rien n'est envoyé en boucle fermée.
    public enum Withheld: Equatable, Sendable {
        case night
        case belowThreshold(glucose: Double)
        case glucoseUnknown
        case predictionUnknown
        case predictionLow(predicted: Double)
        /// L'insuline active couvre déjà la hausse (plancher 110 atteint).
        case insulinOnBoardCovers(insulinOnBoard: Double)
        case tooSmall
        case recentCorrection(minutes: Int)
        /// Relecture juste avant l'envoi : le mode n'est plus la boucle fermée, ou Gluciprote ne pilote plus la pompe.
        case modeChanged
        case notPiloted
        case sensorStale
        /// Le journal d'insuline de Loop n'a pas pu être lu : on ne sait pas ce qui a été injecté.
        case insulinLogUnreadable
        /// Un autre envoi automatique est en cours.
        case sendInProgress
        /// La réservation de cet envoi a expiré : un autre a pu la prendre, rien ne part.
        case reservationExpired
        /// Un verrou de sécurité ou le plafond refuse l'envoi (phrase déjà en clair).
        case refused(String)

        /// La raison en phrase simple, sans « Aucune insuline envoyée : ».
        public var sentence: String {
            switch self {
            case .night:
                return "la nuit, rien ne part seul. Tu peux faire un bolus."
            case .belowThreshold(let glucose):
                return "la glycémie (\(LoopActions.number(glucose, digits: 0)) mg/dL) est sous \(LoopActions.number(ClosedCorrectionPolicy.proposeFrom, digits: 0)), rien ne part seul. Tu peux faire un bolus si tu veux."
            case .glucoseUnknown:
                return "la glycémie n'est pas connue."
            case .predictionUnknown:
                return "la prévision à 30 min n'est pas disponible."
            case .predictionLow(let predicted):
                return "la glycémie devrait redescendre d'elle-même (prévue \(LoopActions.number(predicted, digits: 0)) mg/dL dans 30 min)."
            case .insulinOnBoardCovers(let iob):
                return "l'insuline active (\(LoopActions.number(iob, digits: 1)) U) couvre déjà la hausse."
            case .tooSmall:
                return "la dose calculée est trop petite pour être envoyée."
            case .recentCorrection(let minutes):
                return "une correction est partie il y a \(max(0, minutes)) min."
            case .modeChanged:
                return "la boucle n'est plus en mode fermé."
            case .notPiloted:
                return "Gluciprote ne pilote plus la pompe."
            case .sensorStale:
                return "la glycémie n'est pas à jour (plus de 5 min)."
            case .insulinLogUnreadable:
                return "le journal d'insuline est illisible."
            case .sendInProgress:
                return "une autre dose est en cours d'envoi."
            case .reservationExpired:
                return "la réservation de l'envoi a expiré."
            case .refused(let sentence):
                return sentence
            }
        }

        /// Refus d'un verrou ou du plafond (texte de Loop) en phrase simple.
        public static func fromRefusal(_ why: String) -> Withheld {
            if why.contains(SafetyLock.highIOB.label) {
                return .refused("l'insuline active dépasse \(LoopActions.number(SafetyLocks.highIOBLimit, digits: 0)) U.")
            }
            if why.contains("25 U") { return .refused("le plafond de 25 U sur 3 h est atteint.") }
            let cleaned = why.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return .refused("un verrou de sécurité l'empêche (" + cleaned + ").")
        }

        /// « Aucune insuline envoyée : … »
        public var message: String { "Aucune insuline envoyée : " + sentence }
    }

    /// Ce que fait la boucle d'une correction demandée.
    public enum Decision: Equatable, Sendable {
        /// Envoi automatique de `units` (passe ensuite par tous les verrous, hors de ce fichier).
        case send(units: Double)
        /// Proposition à valider (semi-fermée et ouverte : inchangé, Face ID).
        case propose
        /// Suggestion : notification d'information, rien n'est proposé ni injecté (nuit, sous 190).
        case suggest(Withheld)
        /// Fermée : rien n'est envoyé, notification d'information avec la raison.
        case withheld(Withheld)
    }

    /// - Parameters:
    ///   - glucose: dernière glycémie, mg/dL.
    ///   - predicted30: glycémie prévue dans 30 min ; nil : inconnue (rien n'est envoyé).
    ///   - correction: correction demandée (U), avant les règles de dose automatique.
    ///   - lastInjected: date du dernier envoi automatique RÉELLEMENT parti (journal d'insuline de Loop, ou envoi
    ///     confirmé / peut-être injecté). Une décision non envoyée ne compte jamais (R7-bis).
    public static func decide(mode: LoopMode, glucose: Double?, predicted30: Double?, correction: Double,
                              inMealWindow: Bool, sensitivity: Double, insulinOnBoard: Double,
                              lastInjected: Date?, injectionsReadable: Bool = true, now: Date,
                              timeZone: TimeZone) -> Decision {
        guard mode == .closed else { return .propose }
        if NightWindow.contains(now, timeZone: timeZone) { return .suggest(.night) }
        guard let glucose, glucose.isFinite else { return .withheld(.glucoseUnknown) }
        if glucose < proposeFrom { return .suggest(.belowThreshold(glucose: glucose)) }
        // Journal d'insuline illisible : on ne sait pas ce qui a été injecté, rien ne part.
        guard injectionsReadable else { return .withheld(.insulinLogUnreadable) }
        // Une date dans le futur (horloge) compte comme une dose toute récente : l'espacement ne saute jamais.
        if let lastInjected, now.timeIntervalSince(lastInjected) < automaticSpacing {
            return .withheld(.recentCorrection(minutes: Int((max(0, now.timeIntervalSince(lastInjected)) / 60).rounded())))
        }
        guard let predicted30, predicted30.isFinite else { return .withheld(.predictionUnknown) }
        guard predicted30 > predictedAbove else { return .withheld(.predictionLow(predicted: predicted30)) }
        let units = automaticUnits(correction: correction, inMealWindow: inMealWindow, glucose: glucose,
                                   sensitivity: sensitivity, insulinOnBoard: insulinOnBoard)
        if units >= 0.05 { return .send(units: units) }
        if sensitivity.isFinite, sensitivity > 0, insulinOnBoard.isFinite,
           (glucose - floor) / sensitivity - max(0, insulinOnBoard) < 0.05 {
            return .withheld(.insulinOnBoardCovers(insulinOnBoard: max(0, insulinOnBoard)))
        }
        return .withheld(.tooSmall)
    }

    /// Phrase d'une correction automatique partie : « 0,75 U envoyés : glycémie 193 mg/dL, prévue 210 dans 30 min. »
    public static func sentText(units: Double, glucose: Double?, predicted30: Double?) -> String {
        var text = "\(LoopActions.number(units)) U envoyés"
        var details: [String] = []
        if let glucose, glucose.isFinite { details.append("glycémie \(LoopActions.number(glucose, digits: 0)) mg/dL") }
        if let predicted30, predicted30.isFinite { details.append("prévue \(LoopActions.number(predicted30, digits: 0)) dans 30 min") }
        if !details.isEmpty { text += " : " + details.joined(separator: ", ") }
        return text + "."
    }

    /// Dans les 2 h après un repas (saisi dans Gluciprote) ?
    public static func inMealWindow(lastMeal: Date?, now: Date) -> Bool {
        guard let lastMeal, lastMeal <= now.addingTimeInterval(60) else { return false }
        return now.timeIntervalSince(lastMeal) < mealWindow
    }

    /// Unités d'une correction automatique. 0 : rien à envoyer (la correction redevient une proposition).
    public static func automaticUnits(correction: Double, inMealWindow: Bool, glucose: Double, sensitivity: Double,
                                      insulinOnBoard: Double) -> Double {
        guard correction.isFinite, correction > 0, glucose.isFinite, sensitivity.isFinite, sensitivity > 0,
              insulinOnBoard.isFinite else { return 0 }
        let wanted = inMealWindow ? min(correction, mealMaximum)
                                  : min(correction * outsideMealFraction, outsideMealMaximum)
        let room = (glucose - floor) / sensitivity - max(0, insulinOnBoard)
        return CorrectionPolicy.roundDown(max(0, min(wanted, room)))
    }

    /// Glycémie prévue la plus proche de `now + 30 min` (à 10 min près).
    public static func predicted30(_ predicted: [GlucosePoint], now: Date) -> Double? {
        let target = now.addingTimeInterval(30 * 60)
        guard let point = predicted.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
              abs(point.date.timeIntervalSince(target)) <= 10 * 60, point.mgdl.isFinite else { return nil }
        return point.mgdl
    }

    /// Dernier repas à `now` au plus tard (un repas daté dans le futur est ignoré).
    public static func lastMeal(_ meals: [MealRecord], now: Date) -> Date? {
        meals.map(\.date).filter { $0 <= now.addingTimeInterval(60) }.max()
    }
}
