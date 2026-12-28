import Foundation

// Repas de « Je mange » pour l'onglet Fantôme (lot 11, point 3). L'onglet ne lisait que les repas enregistrés dans
// Gluciprote : un repas annoncé par « Je mange » (glucides estimés, type, heure du bolus) y était « non saisi ».
// Ce fichier le convertit en `MealRecord`, ajouté à `GhostInput.meals` quand aucun repas détaillé ne le couvre.

public enum GhostAnnouncedMeals {
    /// Préfixe de l'identifiant d'un repas venu de « Je mange » (jamais celui d'un repas de Gluciprote).
    public static let idPrefix = "jemange-"
    /// Un repas détaillé saisi à moins de 90 min d'un « Je mange » est le même repas (même seuil que l'appariement
    /// des repas du Fantôme) : le détail prime, rien n'est ajouté.
    static let sameMealMinutes = 90.0

    /// Ce « Je mange » est-il un repas annoncé (identifiant de `MealRecord`) ?
    public static func isAnnounced(_ meal: MealRecord) -> Bool { meal.id?.hasPrefix(idPrefix) == true }

    /// Repas ajoutés : un par annonce qui a envoyé de l'insuline (ou programmé une dose) et qu'aucun repas de
    /// `existing` ne couvre. Une annonce sans aucune dose (écran annulé, « Je ne mange pas ») n'est pas un repas.
    public static func records(announced: [AnnouncedMealEntry], existing: [MealRecord],
                               timeZone: TimeZone) -> [MealRecord] {
        announced.compactMap { entry -> MealRecord? in
            guard entry.carbs.isFinite, entry.carbs > 0, gaveInsulin(entry) else { return nil }
            let covered = existing.contains {
                abs($0.date.timeIntervalSince(entry.date)) <= sameMealMinutes * 60
            }
            guard !covered else { return nil }
            return MealRecord(date: entry.date, carbs: entry.carbs,
                              moment: KalmanCusumDetector.moment(at: entry.date, timeZone: timeZone),
                              id: idPrefix + String(Int(entry.date.timeIntervalSince1970)),
                              habitCarbs: entry.habitCarbs)
        }
    }

    /// `meals` complétés des repas de « Je mange », triés par date.
    public static func merge(_ meals: [MealRecord], announced: [AnnouncedMealEntry],
                             timeZone: TimeZone) -> [MealRecord] {
        guard !announced.isEmpty else { return meals }
        return (meals + records(announced: announced, existing: meals, timeZone: timeZone)).sorted { $0.date < $1.date }
    }

    private static func gaveInsulin(_ entry: AnnouncedMealEntry) -> Bool {
        (entry.sentFirst ?? 0) > 0 || (entry.totalSent ?? 0) > 0 || !(entry.parts ?? []).isEmpty
    }

    /// Libellé de la ligne « Réel » du repas : « Je mange à 20:13, ~65,7 g estimés ».
    public static func rowText(_ meal: MealRecord, time: String) -> String {
        "Je mange à \(time), environ \(MealReview.number(meal.carbs)) g estimés"
    }
}
