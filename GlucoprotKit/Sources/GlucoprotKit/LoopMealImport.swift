import Foundation

/// Ce que la reprise des repas demande à Loop : noter les glucides d'un repas saisi dans Gluciprote seule.
/// Règle : la pompe délivre toute l'insuline et son journal est la seule vérité. La reprise n'inscrit donc jamais de dose.
@MainActor
public protocol LoopMealLogging: AnyObject {
    /// Ajoute à Loop les glucides d'un repas enregistré ailleurs (Gluciprote seule), sauf s'il les a déjà à cette heure.
    /// `bolus` vaut toujours 0 pour la reprise : une dose absente du journal de la pompe n'a pas été injectée. `saved` est faux si Loop a refusé ; `carbEntryID` est l'entrée
    /// de glucides créée ou retrouvée (`LoopCarbEntry.id`), `carbEntryFound` vrai si elle était déjà là ;
    /// `manualDoseID` : dose notée par `logBolus`, nil pour la reprise (bolus 0).
    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?)
    /// Comme ci-dessus, avec l'origine connue de l'app : `fromAppEstimate` vrai pour un repas lié à un épisode automatique
    /// (estimation de l'app). Une saisie de l'utilisateur ou une origine inconnue (faux) s'additionne, jamais bloquée par la protection.
    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String, fromAppEstimate: Bool) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?)
}

extension LoopMealLogging {
    public func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String, fromAppEstimate: Bool) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) {
        await logMealIfMissing(date: date, carbs: carbs, bolus: bolus, foodType: foodType)
    }
}

/// Reprise des repas des 8 dernières heures saisis dans Gluciprote seule (corps de `importMeals`, sorti pour être testé).
public enum LoopMealImport {
    /// Fenêtre de reprise des repas saisis dans Gluciprote seule. Deux définitions existent (ici et
    /// `EstimateProtection.resumeWindow` dans LoopV4Kit, qui ne sont pas liées par dépendance) : le connecteur Loop prend le
    /// maximum des deux durées de protection, elles ne peuvent donc pas diverger vers le bas.
    public static let resumeWindow: TimeInterval = 8 * 3600
    /// Marge ajoutée à la fenêtre pour la protection contre les doublons.
    public static let protectionMargin: TimeInterval = 3600
    public static var protectionDuration: TimeInterval { resumeWindow + protectionMargin }

    @MainActor
    static func run(meals: [Meal], now: Date, bridge: some LoopMealLogging) async {
        let since = now.addingTimeInterval(-resumeWindow)
        for meal in meals where meal.date > since && !LoopMealLog.contains(meal.id) {
            // Un repas daté dans le futur (au-delà de 60 s d'écart d'horloge) n'est jamais repris automatiquement : il est
            // marqué comme traité, même quand son heure arrive.
            if meal.date > now.addingTimeInterval(60) { LoopMealLog.insert(meal.id); continue }
            guard meal.date <= now else { continue }
            // Sans glucides, rien à envoyer : l'insuline n'est jamais reprise.
            guard meal.carbs > 0 else { continue }
            // « Ajouter sans dose » (repas oublié) : ni glucides ni dose pour Loop, jamais repris.
            guard meal.loopWithoutDose != true else { continue }
            // Noté avant l'envoi, retiré seulement si Loop refuse : jamais deux envois du même repas.
            LoopMealLog.insert(meal.id)
            let result = await bridge.logMealIfMissing(date: meal.date, carbs: meal.carbs, bolus: 0, foodType: meal.moment?.emoji ?? "🍽",
                                                         fromAppEstimate: meal.automaticEpisodeID != nil)
            if !result.saved {
                LoopMealLog.remove(meal.id)
            } else if result.carbEntryID != nil {
                // Entrée retrouvée : pas créée par Gluciprote, gardée pour Santé mais jamais corrigée.
                LoopMealLog.link(meal: meal.id, LoopMealLink(
                    carbSyncIDs: result.carbEntryID.map { [$0.uuidString] } ?? [], sentCarbs: meal.carbs, sentDate: meal.date,
                    manualDoseSyncID: nil, sentDoseUnits: nil, sentDoseDate: nil, carbsReadOnly: result.carbEntryFound))
            }
        }
        LoopMealLog.keep(meals.filter { $0.date > since }.map(\.id))
    }
}
