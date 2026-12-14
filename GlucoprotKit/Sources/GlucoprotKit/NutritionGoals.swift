// Objectifs nutritionnels réglables : constantes par défaut et règles pures (l'instant est passé en paramètre).
import Foundation

enum NutritionGoals {
    static let defaultFatPercent = 35.0
    static let defaultSatFatPercent = 10.0
    static let defaultFiberGrams = 30.0
    static let defaultTimeInRangePercent = 70.0
    static let defaultTimeBelowPercent = 4.0
    /// Limites sans profil (calories inconnues).
    static let fatGramsWithoutProfile = 70.0
    static let satFatGramsWithoutProfile = 20.0
    /// Énergie d'un gramme de lipide, en kcal.
    static let kcalPerFatGram = 9.0

    /// Calories du jour : valeur imposée, sinon calcul `energyNeeds`. nil si inconnues.
    static func calorieGoal(_ settings: Settings, now: Date) -> Double? {
        if let forced = settings.calorieGoalOverride, forced > 0 { return forced }
        return settings.energyNeeds(now: now)?.goal
    }

    /// Lipides max (g) : grammes imposés, sinon calories × % ÷ 9, sinon 70 g.
    static func fatMax(_ settings: Settings, now: Date) -> Double {
        if let grams = settings.fatGoalGrams, grams > 0 { return grams }
        guard let kcal = calorieGoal(settings, now: now) else { return fatGramsWithoutProfile }
        return kcal * settings.fatGoalPercent / 100 / kcalPerFatGram
    }

    /// Saturées max (g), arrondies comme en v98 : calories × % ÷ 9, sinon 20 g.
    static func satFatMax(_ settings: Settings, now: Date) -> Double {
        guard let kcal = calorieGoal(settings, now: now) else { return satFatGramsWithoutProfile }
        return (kcal * settings.satFatPercent / 100 / kcalPerFatGram).rounded()
    }

    static func fiberGoal(_ settings: Settings) -> Double { settings.fiberGoal }
}
