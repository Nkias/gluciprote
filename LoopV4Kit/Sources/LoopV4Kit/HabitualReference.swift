import Foundation

// V106 lot F (décision de conception) : « Dose repas habituel : moyenne sur 2 mois des repas déclarés ».
// Quantité de référence AFFICHÉE à la sélection « Je mange, repas habituel », modifiable pour le repas du jour.
// Elle ne remplace jamais l'estimation basse de `MealHabits` : la dose automatique d'un repas non déclaré, la carte
// et le rappel de l'heure du repas restent calculés comme avant. Fonctions pures.

/// Quantité de référence d'un moment de repas : moyenne des repas déclarés.
public struct HabitualReference: Equatable, Sendable {
    /// Moyenne arithmétique des glucides des repas déclarés, arrondie au gramme.
    public var carbs: Double
    /// Nombre de repas moyennés.
    public var meals: Int
    /// Vrai : repas du même type de jour (semaine, ou week-end et jours fériés) ; faux : repli sur le moment seul.
    public var sameDayKind: Bool

    public init(carbs: Double, meals: Int, sameDayKind: Bool) {
        self.carbs = carbs
        self.meals = meals
        self.sameDayKind = sameDayKind
    }

    /// Fenêtre de la moyenne : 60 jours.
    public static let historyDays = 60.0
    /// Sous 5 repas du même type de jour : moyenne sur le moment seul, tous jours confondus.
    public static let minMealsPerDayKind = 5
    /// Sous 3 repas déclarés, pas de moyenne : un ou deux repas ne font pas une habitude (dans le doute, la quantité
    /// proposée reste l'estimation basse).
    public static let minMeals = 3
    /// Bornes de la quantité d'un repas sur l'écran de quantité, en g (250 g : maximum d'une saisie de glucides de Loop).
    public static let minimumCarbs = 1.0
    public static let maximumCarbs = 250.0

    /// Moyenne des repas déclarés du moment `moment` sur les 60 jours qui précèdent `now`, pour le type de jour de
    /// `now`. `meals` : repas connus ; ceux annoncés par « Je mange » (jamais déclarés) sont écartés, comme les repas
    /// illisibles, nuls ou datés après `now`. Deux saisies du même moment à moins de 45 min comptent pour un seul
    /// repas ; les petits-déjeuners sont nettoyés comme pour les habitudes. nil : moins de 3 repas déclarés.
    public static func of(_ moment: MealMoment, meals: [MealRecord], now: Date, timeZone: TimeZone) -> HabitualReference? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = now.addingTimeInterval(-historyDays * 86400)
        let kept = meals.filter {
            $0.moment == moment && !GhostAnnouncedMeals.isAnnounced($0) && $0.date >= start && $0.date <= now
                && $0.carbs.isFinite && $0.carbs > 0
        }
        let all = moment == .breakfast ? MealHabits.cleanedBreakfasts(kept, calendar: calendar) : merged(kept)
        let kind = DayKind.of(now, timeZone: timeZone)
        let own = all.filter { DayKind.of($0.date, timeZone: timeZone) == kind }
        let sameKind = own.count >= minMealsPerDayKind
        let sample = sameKind ? own : all
        guard sample.count >= minMeals else { return nil }
        let mean = (sample.reduce(0) { $0 + $1.carbs } / Double(sample.count)).rounded()
        guard mean.isFinite, mean >= minimumCarbs else { return nil }
        return HabitualReference(carbs: mean, meals: sample.count, sameDayKind: sameKind)
    }

    /// Saisies du même moment à moins de 45 min de la précédente : un seul repas (heure de la première, glucides
    /// additionnés), comme `MealHabits.cleanedBreakfasts` le fait pour le petit-déjeuner.
    private static func merged(_ meals: [MealRecord]) -> [MealRecord] {
        var result: [MealRecord] = []
        for meal in meals.sorted(by: { $0.date < $1.date }) {
            if let last = result.last, meal.date.timeIntervalSince(last.date) < MealHabits.sameMealMinutes * 60 {
                result[result.count - 1].carbs += meal.carbs
            } else {
                result.append(meal)
            }
        }
        return result
    }

    /// Glucides retenus sur l'écran de quantité : 1 à 250 g, au gramme. nil : illisible ou hors bornes, rien à proposer.
    public static func entered(_ grams: Double) -> Double? {
        guard grams.isFinite else { return nil }
        let value = grams.rounded()
        return value >= minimumCarbs && value <= maximumCarbs ? value : nil
    }
}

/// Ce que l'écran de quantité affiche à la sélection « Repas habituel ».
public struct HabitualMealOffer: Equatable, Sendable {
    public var moment: MealMoment
    /// Quantité proposée pour le repas du jour, au gramme, de 1 à 250 g.
    public var grams: Double
    /// Glucides que la V105 retenait pour ce « Je mange » (estimation basse multipliée par la taille réglée). Ils
    /// restent ceux que les habitudes comptent (`AnnouncedMealEntry.habitCarbs`), quelle que soit la quantité du jour.
    public var habitCarbs: Double
    /// Vrai : moyenne des repas déclarés ; faux : estimation basse des habitudes, comme avant la V106.
    public var fromDeclaredMeals: Bool
    /// D'où vient cette quantité.
    public var detail: String

    public init(moment: MealMoment, grams: Double, habitCarbs: Double, fromDeclaredMeals: Bool, detail: String) {
        self.moment = moment
        self.grams = grams
        self.habitCarbs = habitCarbs
        self.fromDeclaredMeals = fromDeclaredMeals
        self.detail = detail
    }
}

public extension HabitualReference {
    /// Quantité proposée à la sélection « Je mange, repas habituel ». `reference` : repère actuel de « Je mange »
    /// (moment et estimation basse de l'habitude). `meals` : repas connus (les repas annoncés sont écartés).
    /// La moyenne des repas déclarés remplace l'estimation basse quand elle existe ; la taille réglée pour le repas
    /// habituel s'applique dans les deux cas, comme avant. nil : aucune quantité lisible d'au moins 1 g.
    static func offer(reference: AnnouncedMealReference, meals: [MealRecord], settings: AnnouncedMealSettings,
                      now: Date, timeZone: TimeZone) -> HabitualMealOffer? {
        let size = settings.clamped().size[.usual] ?? 1
        let declared = of(reference.moment, meals: meals, now: now, timeZone: timeZone)
        let base = declared?.carbs ?? reference.carbs
        guard base.isFinite, base > 0 else { return nil }
        let wanted = (base * size).rounded()
        guard wanted.isFinite, wanted >= minimumCarbs else { return nil }
        let grams = min(wanted, maximumCarbs)

        let moment = reference.moment.frenchLabel.lowercased()
        let sized = abs(size - 1) > 0.001
        var detail: String
        if let declared {
            let days: String
            if declared.sameDayKind {
                days = DayKind.of(now, timeZone: timeZone) == .workday ? "jours de semaine" : "week-ends et jours fériés"
            } else {
                days = "tous les jours confondus"
            }
            detail = "Moyenne de \(declared.meals) repas déclarés sur les 60 derniers jours (\(moment), \(days))"
            detail += sized
                ? " : \(number(declared.carbs)) g. Ta taille réglée pour le repas habituel (×\(number(size))) donne \(number(wanted)) g."
                : "."
        } else {
            detail = "Moins de \(minMeals) repas déclarés sur les 60 derniers jours (\(moment)) : "
                + "c'est l'estimation basse de tes habitudes, comme avant."
            if sized { detail += " Ta taille réglée pour le repas habituel (×\(number(size))) est comprise." }
        }
        if wanted > maximumCarbs { detail += " La quantité est limitée à \(number(maximumCarbs)) g." }
        // Même formule que `AnnouncedMeal.plan` : les glucides du plan de la V105. Jamais une valeur non finie.
        let before = max(0, reference.carbs * size)
        return HabitualMealOffer(moment: reference.moment, grams: grams, habitCarbs: before.isFinite ? before : 0,
                                 fromDeclaredMeals: declared != nil, detail: detail)
    }

    /// Entrées de `AnnouncedMeal.plan` pour la quantité retenue sur l'écran. Cette quantité est déjà celle du repas
    /// du jour : la taille du repas habituel vaut 1 pour ce calcul, pour ne pas être appliquée deux fois. Les autres
    /// réglages (parts, autres types) sont rendus tels quels. nil : quantité illisible ou hors bornes.
    static func planInputs(moment: MealMoment, chosenGrams: Double, settings: AnnouncedMealSettings)
        -> (reference: AnnouncedMealReference, settings: AnnouncedMealSettings)? {
        guard let grams = entered(chosenGrams) else { return nil }
        var used = settings
        used.size[.usual] = 1
        return (AnnouncedMealReference(moment: moment, carbs: grams), used)
    }

    private static func number(_ value: Double) -> String { LoopActionsText.number(value) }
}
