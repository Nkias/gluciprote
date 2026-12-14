import Foundation

/// Glucides d'un repas saisi avec dose hors épisode : retenus pendant le délai de 20 s, envoyés une seule fois après l'admission.
/// Règle : jamais d'insuline ici, la pompe fait foi ; seuls les glucides passent (bolus 0).
enum EnteredMealCarbs {
    /// Inscrit le repas dans `LoopMealLog` : la reprise des repas ne l'envoie plus tant qu'il y reste.
    @MainActor
    static func reserve(_ mealID: UUID) { LoopMealLog.insert(mealID) }

    /// Retire le repas du journal : la reprise envoie ses glucides une fois, avec un bolus de 0.
    @MainActor
    static func release(_ mealID: UUID) { LoopMealLog.remove(mealID) }

    /// Après l'admission de la dose par Loop : retrouve l'entrée de glucides existante (même heure, même quantité) ou
    /// la crée, jamais deux. Vrai si Loop a les glucides ; sinon le repas est libéré pour que la reprise les renvoie.
    @MainActor
    static func sendAfterAdmission(meal: Meal, carbs: Double, foodType: String, bridge: some LoopMealLogging) async -> Bool {
        reserve(meal.id)
        let result = await bridge.logMealIfMissing(date: meal.date, carbs: carbs, bolus: 0, foodType: foodType)
        guard result.saved else {
            release(meal.id)
            return false
        }
        if let id = result.carbEntryID {
            LoopMealLog.link(meal: meal.id, LoopMealLink(carbSyncIDs: [id.uuidString], sentCarbs: meal.carbs, sentDate: meal.date,
                                                         carbsReadOnly: result.carbEntryFound))
        }
        return true
    }

    /// Retour de l'écran Bolus du second repas. Vrai si une dose a été inscrite (glucides déjà liés ou libérés).
    /// Sans dose (écran fermé sans Face ID) : repas marqué « dose annulée », libéré, glucides envoyés une fois avec bolus 0.
    /// Dose sans identifiant de glucides : dose gardée, repas libéré, la reprise retrouve l'entrée si l'écran l'a créée.
    /// Repas absent du magasin : libéré quand même. Jamais de dose inscrite dans Loop ici.
    @MainActor
    @discardableResult
    static func settleSecondMealBolus(mealID: UUID, dose: Double?, carbID: UUID?, meals: inout [Meal]) -> Bool {
        guard let index = meals.firstIndex(where: { $0.id == mealID }) else {
            release(mealID)
            return false
        }
        guard let dose else {
            meals[index].loopDoseCancelled = true
            release(mealID)
            return false
        }
        meals[index].bolus = dose
        meals[index].loopDoseCancelled = nil
        if let carbID {
            LoopMealLog.link(meal: mealID, LoopMealLink(carbSyncIDs: [carbID.uuidString], sentCarbs: meals[index].carbs,
                                                       sentDate: meals[index].date))
        } else {
            release(mealID)
        }
        return true
    }
}
