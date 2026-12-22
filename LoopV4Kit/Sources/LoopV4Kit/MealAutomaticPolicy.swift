import Foundation

/// R8a, décision de conception. Décisions pures, sans commande de pompe.
public enum MealAutomaticPolicy {
    public static let duplicateWindow: TimeInterval = 30 * 60
    public static let ceilingMessage = "Plafond de 25 U sur 3 h atteint : valide la dose avec Face ID"

    /// Chaque part est plafonnée, le reliquat ne part qu'après confirmation et nouvel examen des verrous.
    /// Dose indiquée par l'utilisateur (`indicated`) : jamais découpée, la dose entière part en un seul envoi.
    public static func nextPart(_ total: Double, indicated: Bool = false) -> Double {
        guard total.isFinite, total > 0 else { return 0 }
        if indicated { return AutoMealDosing.roundDown(total) }
        return AutoMealDosing.roundDown(min(total, AutoMealDosing.maximumStep))
    }

    /// Reste à envoyer plus tard après une première part : toujours nil pour une dose indiquée.
    public static func remainder(total: Double, part: Double, indicated: Bool) -> Double? {
        guard !indicated, total.isFinite, part.isFinite, total > part else { return nil }
        let rest = AutoMealDosing.roundDown(total - part)
        return rest > 0 ? rest : nil
    }

    /// Plafond d'un envoi : 5 U pour une dose automatique, la dose indiquée entière (jusqu'à 25 U) sinon refusée en bloc.
    public static func exceedsSingleSend(units: Double, indicated: Bool) -> Bool {
        units > (indicated ? BolusCeiling.limit : AutoMealDosing.maximumStep)
    }

    public static func sendsAutomatically(mode: LoopMode) -> Bool { mode == .closed }

    public static func isSecondMeal(lastMeal: Date?, now: Date) -> Bool {
        guard let lastMeal else { return false }
        // Une date future ne permet jamais de contourner le refus.
        return now.timeIntervalSince(lastMeal) < duplicateWindow
    }

    public static func refusal(mode: LoopMode, units: Double, insulinOnBoard: Double?,
                               now: Date, timeZone: TimeZone,
                               insulinOnBoardLimit: Double = AutoMealDosing.mealInsulinOnBoardLimit,
                               indicated: Bool = false) -> String? {
        guard sendsAutomatically(mode: mode) else { return "la boucle n'est plus en mode fermé." }
        if NightWindow.contains(now, timeZone: timeZone) { return "la nuit, rien ne part seul." }
        guard units.isFinite, units > 0, !exceedsSingleSend(units: units, indicated: indicated) else {
            if indicated { return "la dose indiquée doit être comprise entre 0 et 25 U." }
            return "la dose automatique doit être comprise entre 0 et 5 U, sans dépasser 5 U par envoi."
        }
        guard let insulinOnBoard, insulinOnBoard.isFinite else { return "l'insuline active est inconnue." }
        if insulinOnBoard > insulinOnBoardLimit { return "l'insuline active dépasse \(LoopActions.number(insulinOnBoardLimit)) U" }
        return nil
    }

    public static func refusalText(_ reason: String) -> String {
        // « 25 U » isolé seulement : « 3,25 U » ou « 125 U » ne parlent pas du plafond (audit m1).
        if reason.range(of: #"(?<![\d,.])25 U"#, options: .regularExpression) != nil { return ceilingMessage }
        return "Aucune insuline envoyée : " + reason
    }
}
