import Foundation

/// Montée hors des heures habituelles (v98, R9). Décision pure, sans commande de pompe ni lecture du système.
/// Fermée : un repas automatique prudent démarre seul (dans tous les verrous de `startAutoMeal`). Semi-fermée et
/// ouverte : la question « Apéro ou goûter ? » reste posée, comme avant. La nuit (0 h à 6 h) : rien, jamais.
public enum OffMealRise {
    /// Ce que l'alerte déclenche.
    public enum Action: Equatable, Sendable {
        /// Aucune suite (pas d'alerte, nuit, repas en cours ou annoncé, déjà traitée il y a moins de 90 min).
        case nothing
        /// Semi-fermée, ouverte : poser « Apéro ou goûter ? », la garder dans l'`AlertInbox` et au journal.
        case askSnack
        /// Fermée : démarrer un repas automatique prudent.
        case startMeal(Plan)
        /// Fermée : démarrage impossible faute d'estimation ; rien n'est envoyé, la raison est annoncée.
        case cannotStart(String)
    }

    /// Repas automatique prudent : repas habituel le plus proche, estimation la plus petite.
    public struct Plan: Equatable, Sendable {
        public var moment: MealMoment
        public var units: Double
    }

    public static let noEstimateReason = "aucune estimation de repas habituel n'est disponible."
    /// Sans habitude de petit-déjeuner connue : comportement prudent, aucun départ de 6 h à 7 h.
    public static let wakeReason = "entre 6 h et 7 h, la glycémie remonte au réveil : rien ne part seul hors repas."
    /// Avec une habitude connue : montée du matin avant l'heure habituelle du petit-déjeuner.
    public static let beforeBreakfastReason = "la glycémie remonte au réveil, avant l'heure habituelle du petit-déjeuner : rien ne part seul hors repas."
    /// Fenêtre autour de l'heure habituelle du petit-déjeuner : ± 45 min, comme `MealHabits.sameMealMinutes` (deux
    /// saisies à moins de 45 min = le même repas), donc l'écart naturel d'un petit-déjeuner d'un jour à l'autre.
    public static let breakfastWindowMinutes = 45
    public static let unknownDataReason = "la glycémie, l'insuline active ou la sensibilité est inconnue."
    public static let noMarginReason = "la glycémie ne laisse aucune marge pour une dose hors repas."

    /// R10 : plan prudent d'un départ hors repas (montée, ou repas détecté par l'algorithme sur mesure).
    /// Total borné à max(0, (G − cible) ÷ sensibilité − insuline active) (valeurs de Loop) ET à l'estimation prudente ;
    /// aucun départ le matin avant l'heure habituelle du petit-déjeuner (rebond du réveil, compression). Cette heure
    /// vient des habitudes du type de jour (semaine, week-end, jours fériés) : un départ dans la fenêtre de ± 45 min
    /// est le petit-déjeuner et passe. Sans habitude fiable (absente, ou moins de 30 repas connus) : aucun départ de
    /// 6 h à 7 h, comme avant. Le verrou général de 8 U s'applique ensuite.
    public static func guardedUnits(estimate: Double, glucose: Double?, target: Double, sensitivity: Double,
                                    insulinOnBoard: Double?, now: Date, timeZone: TimeZone,
                                    habits: [MealHabit] = []) -> Result<Double, Refusal> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let refusal = wakeRefusal(now: now, calendar: calendar, habits: habits) { return .failure(refusal) }
        guard estimate.isFinite, estimate > 0, let glucose, glucose.isFinite, let insulinOnBoard, insulinOnBoard.isFinite,
              target.isFinite, sensitivity.isFinite, sensitivity > 0 else { return .failure(Refusal(unknownDataReason)) }
        let bound = (glucose - target) / sensitivity - max(0, insulinOnBoard)
        let units = AutoMealDosing.roundDown(max(0, min(estimate, bound)))
        return units >= CorrectionPolicy.pumpStep ? .success(units) : .failure(Refusal(noMarginReason))
    }

    /// Montée du réveil : nil si le départ est permis. La nuit (avant 6 h) relève des autres verrous.
    static func wakeRefusal(now: Date, calendar: Calendar, habits: [MealHabit]) -> Refusal? {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let hour = parts.hour ?? 0
        guard hour >= 6 else { return nil }
        let kind = DayKind.of(now, timeZone: calendar.timeZone)
        guard let usual = habits.first(where: { $0.moment == .breakfast && $0.dayKind == kind && !$0.insufficientHistory }),
              let usualHour = usual.usualStart.hour, let usualMinute = usual.usualStart.minute else {
            return hour == 6 ? Refusal(wakeReason) : nil
        }
        let nowMinutes = hour * 60 + (parts.minute ?? 0)
        // Le matin seulement : après la fenêtre (ou si l'habitude est tardive et déjà passée), rien ne bloque.
        return nowMinutes < usualHour * 60 + usualMinute - breakfastWindowMinutes ? Refusal(beforeBreakfastReason) : nil
    }

    public struct Refusal: Error, Equatable, Sendable {
        public var reason: String
        public init(_ reason: String) { self.reason = reason }
    }

    /// Moment = repas habituel le plus proche de l'heure (jour de même type), estimation = la PLUS PETITE des
    /// estimations des repas habituels (glucides estimés ÷ rapport glucides), arrondie vers le bas.
    /// nil : aucun repas habituel connu, ou rapport glucides illisible.
    public static func prudentPlan(habits: [MealHabit], carbRatio: Double, now: Date, timeZone: TimeZone) -> Plan? {
        guard carbRatio.isFinite, carbRatio > 0 else { return nil }
        let kind = DayKind.of(now, timeZone: timeZone)
        let sameKind = habits.filter { $0.dayKind == kind }
        let pool = sameKind.isEmpty ? habits : sameKind
        let estimates = pool.compactMap { habit -> Double? in
            guard habit.estimatedCarbs.isFinite, habit.estimatedCarbs > 0 else { return nil }
            let units = habit.estimatedCarbs / carbRatio
            return units.isFinite && units > 0 ? units : nil
        }
        guard let smallest = estimates.min() else { return nil }
        let units = AutoMealDosing.roundDown(smallest)
        guard units > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let nowComponents = calendar.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (nowComponents.hour ?? 0) * 60 + (nowComponents.minute ?? 0)
        let nearest = pool.compactMap { habit -> (MealHabit, Int)? in
            guard let hour = habit.usualStart.hour, let minute = habit.usualStart.minute else { return nil }
            return (habit, abs(hour * 60 + minute - nowMinutes))
        }.min { $0.1 < $1.1 }?.0
        guard let moment = nearest?.moment else { return nil }
        return Plan(moment: moment, units: units)
    }

    /// Décision sur l'alerte « montée hors des heures habituelles ». La nuit et un repas en cours ou annoncé :
    /// rien, quel que soit le mode (mêmes règles que `AnnouncedMeal.shouldAskSnack`).
    public static func decide(alert: MealAlert?, mode: LoopMode, now: Date, timeZone: TimeZone, autoMealActive: Bool,
                              lastAsked: Date?, lastAnnounced: Date?, habits: [MealHabit], carbRatio: Double,
                              glucose: Double? = nil, target: Double = 100, sensitivity: Double = 0,
                              insulinOnBoard: Double? = nil) -> Action {
        guard AnnouncedMeal.shouldAskSnack(alert: alert, now: now, timeZone: timeZone, autoMealActive: autoMealActive,
                                           lastAsked: lastAsked, lastAnnounced: lastAnnounced) else { return .nothing }
        guard mode == .closed else { return .askSnack }
        guard let plan = prudentPlan(habits: habits, carbRatio: carbRatio, now: now, timeZone: timeZone) else {
            return .cannotStart(noEstimateReason)
        }
        switch guardedUnits(estimate: plan.units, glucose: glucose, target: target, sensitivity: sensitivity,
                            insulinOnBoard: insulinOnBoard, now: now, timeZone: timeZone,
                            habits: habits) {
        case .success(let units): return .startMeal(Plan(moment: plan.moment, units: units))
        case .failure(let refusal): return .cannotStart(refusal.reason)
        }
    }

    /// Filtre uniquement les départs issus du signal du moteur sur mesure.
    /// Les questions et les refus restent visibles, quel que soit le pilote.
    public static func routed(_ action: Action, algorithm: AutomaticAlgorithm) -> Action {
        guard case .startMeal = action, algorithm != .custom else { return action }
        return .cannotStart("le signal hors horaire est en observation avec le pilote " + algorithm.title + ".")
    }

    /// Un geste admis dans le circuit des restes conserve ses propres validations.
    /// Une origine absente ou automatique ne suffit jamais à établir un tel geste.
    public static func needsCustomPilot(detected: Bool, habitualReminder: Bool,
                                        resumed: Bool, origin: DoseOrigin?) -> Bool {
        guard detected || habitualReminder else { return false }
        return !(resumed && origin?.isUserDecision == true)
    }

    /// Ne donne aucune autorisation de dose. Les autres contrôles restent obligatoires.
    public static func pilotMismatch(requiresCustom: Bool, algorithm: AutomaticAlgorithm, mode: LoopMode) -> String? {
        guard requiresCustom, algorithm != .custom || mode != .closed else { return nil }
        return "Repas détecté automatiquement hors pilotage Gluciprote en boucle fermée. Pilote enregistré " + algorithm.title + ", mode " + mode.title.lowercased() + "."
    }

    /// Notification d'information quand le repas prudent a démarré.
    public static func startedText(units: Double) -> String {
        "Montée hors repas : un repas automatique prudent a démarré (\(LoopActions.number(units)) U au plus). Saisis ce que tu manges pour ajuster."
    }

    public static let startedTitle = "Montée hors repas"

    /// Notification d'information quand rien ne part.
    public static func notStartedText(_ reason: String) -> String {
        "Montée hors repas : " + MealAutomaticPolicy.refusalText(reason)
    }

    /// Question « Apéro ou goûter ? » au journal des actions et dans l'`AlertInbox`.
    public static let questionJournalText = "Montée hors des heures habituelles : « Apéro ou goûter ? » posé. Réponds depuis la notification, ou saisis le repas avec « Je mange »."
}
