import Foundation

// « Je mange » (points 61 et 62) : toute la dose part au geste, calculée sur les glucides. Logique pure.
// Dose = glucides ÷ ratio + correction − insuline active (comme BolusPreview). Le plancher de 90 mg/dL ne retient plus
// de part : il réduit seulement la correction. « Plus » et « Moins » multiplient les glucides, jamais l'insuline.

public enum AnnouncedMealWholeDose {
    public static let moreFactor = AutoMealSize.larger.factor
    public static let lessFactor = AutoMealSize.smaller.factor

    /// Dose entière en unités (non arrondie, non plafonnée), 0 si ratio ou glucides illisibles.
    /// Correction : (glycémie − cible) ÷ sensibilité, jamais au-dessus de (glycémie − 90) ÷ sensibilité (plancher).
    /// Glycémie, cible ou sensibilité absentes : correction nulle (moins d'insuline que d'ajouter une correction positive).
    public static func units(carbs: Double, carbRatio: Double, glucose: Double?, target: Double?,
                             sensitivity: Double, insulinOnBoard: Double) -> Double {
        guard carbs.isFinite, carbs > 0, carbRatio.isFinite, carbRatio > 0 else { return 0 }
        // Insuline active inconnue ou illisible : calcul refusé (0 U), jamais traitée comme 0.
        guard insulinOnBoard.isFinite else { return 0 }
        var correction = 0.0
        if let glucose, let target, glucose.isFinite, target.isFinite, sensitivity.isFinite, sensitivity > 0 {
            correction = min((glucose - target) / sensitivity, (glucose - AnnouncedMeal.glucoseFloor) / sensitivity)
        }
        let iob = max(0, insulinOnBoard)
        return max(0, carbs / carbRatio + correction - iob)
    }

    /// Dose d'un repas « Plus » ou « Moins » : les glucides sont multipliés, puis même calcul.
    public static func units(carbs: Double, choice: MealTimeDose.Choice, carbRatio: Double, glucose: Double?,
                             target: Double?, sensitivity: Double, insulinOnBoard: Double) -> Double {
        units(carbs: carbs * (choice == .more ? moreFactor : lessFactor), carbRatio: carbRatio, glucose: glucose,
              target: target, sensitivity: sensitivity, insulinOnBoard: insulinOnBoard)
    }
}
