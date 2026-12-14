// Bolus en cours : fin estimée et texte en clair (fonctions pures, sans horloge).
import Foundation

public enum BolusInProgress {
    /// Durée fixe d'un bolus (amorçage, délai de la pompe), en minutes.
    public static let fixedMinutes: Double = 3
    /// Durée par unité délivrée, en minutes (0,7 min par unité).
    public static let minutesPerUnit: Double = 0.7
    /// Secondes par minute (évite les erreurs d'arrondi des flottants : le calcul se fait en secondes).
    private static let secondsPerMinute: Double = 60

    /// Durée estimée du bolus, arrondie à la minute entière.
    /// Règle d'arrondi : à la minute la plus proche, la demi-minute exacte vers le haut (6,5 min donne 7 min,
    /// 13,5 min donne 14 min). L'arrondi porte sur la durée, pas sur l'heure de départ : départ + 3 min reste exact.
    public static func roundedMinutes(units: Double) -> Double {
        validatedRoundedMinutes(units: units) ?? fixedMinutes
    }

    /// Même calcul, explicite en secondes (180 + 42 × unités), mais nil si la dose n'est pas un nombre fini positif ou nul.
    /// `roundedMinutes` retombe alors sur la durée fixe seule, sans plantage.
    public static func validatedRoundedMinutes(units: Double) -> Double? {
        guard units.isFinite, units >= 0 else { return nil }
        let seconds = fixedMinutes * secondsPerMinute + minutesPerUnit * secondsPerMinute * units
        return ((seconds + secondsPerMinute / 2) / secondsPerMinute).rounded(.down)
    }

    /// Heure de fin estimée : départ + durée arrondie (voir `roundedMinutes`).
    public static func estimatedEnd(start: Date, units: Double) -> Date {
        start.addingTimeInterval(roundedMinutes(units: units) * secondsPerMinute)
    }

    /// « bolus de 5 U en cours, fin estimée vers 14:07 » (virgule décimale, heure du fuseau donné).
    public static func text(units: Double, start: Date, timeZone: TimeZone) -> String {
        let end = estimatedEnd(start: start, units: units)
        return "bolus de \(LoopActions.number(units)) U en cours, fin estimée vers \(LoopActions.time(end, timeZone))"
    }

    /// Point 65, texte du récit rendu à Gluciprote pendant la mise en attente :
    /// « en attente de la fin du bolus de 5 U, fin estimée vers 14:07 » (commence par `MealDoseHoldPolicy.waitingText`).
    public static func waitingText(units: Double, start: Date, timeZone: TimeZone) -> String {
        let end = estimatedEnd(start: start, units: units)
        return MealDoseHoldPolicy.waitingText
            + " de \(LoopActions.number(units)) U, fin estimée vers \(LoopActions.time(end, timeZone))"
    }
}
