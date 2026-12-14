import Foundation

/// Repas ajouté après coup (repas oublié, L4-T2) : références de la fenêtre pour `LateMealPolicy`, puis envoi à Loop.
/// Règle de l'utilisateur : seules les glucides estimées par l'application sont remplacées ; aucune insuline n'est jamais envoyée ici.
enum LateMealDelivery {
    /// Références du moment pour la politique. L'origine n'est `estimatedByApp` que si elle est certaine :
    /// estimation remplaçable du repas automatique en cours, relue dans Loop, sans repas de Gluciprote lié. Les repas de Gluciprote sont
    /// des saisies de l'utilisateur ; tout le reste est inconnu et s'additionne. Un repas « sans dose » n'est pas dans Loop : écarté.
    static func references(meals: [Meal], excluding mealID: UUID, links: [UUID: LoopMealLink],
                           estimatedCarbEntryID: UUID?, loopEntries: [LoopCarbEntry]) -> [LateMealReference] {
        references(meals: meals, excluding: mealID, links: links,
                   estimatedCarbEntryIDs: estimatedCarbEntryID.map { [$0] } ?? [], loopEntries: loopEntries)
    }

    /// Toutes les estimations de l'app (épisode en cours et liste protégée) sont `estimatedByApp`, sans repas de Gluciprote lié.
    static func references(meals: [Meal], excluding mealID: UUID, links: [UUID: LoopMealLink],
                           estimatedCarbEntryIDs: Set<UUID>, loopEntries: [LoopCarbEntry]) -> [LateMealReference] {
        var result: [LateMealReference] = meals
            .filter { $0.id != mealID && $0.carbs > 0 && $0.loopWithoutDose != true }
            .map { LateMealReference(date: $0.date, estimatedCarbs: $0.carbs, source: .enteredByUser) }
        // Seule l'estimation du repas automatique en cours (remplaçable) est `estimatedByApp` ; une saisie de l'utilisateur jamais.
        guard !estimatedCarbEntryIDs.isEmpty else { return result }
        let linked = Set(links.values.flatMap(\.carbSyncIDs).compactMap(UUID.init(uuidString:)))
        for entry in loopEntries where estimatedCarbEntryIDs.contains(entry.id) && !linked.contains(entry.id) && entry.grams > 0 {
            result.append(LateMealReference(date: entry.date, estimatedCarbs: entry.grams, source: .estimatedByApp))
        }
        return result
    }

    /// Estimations de l'app à remplacer : celles de la fenêtre de la politique (3 h pile incluse), hors repas de Gluciprote liés.
    static func estimatesToReplace(mealDate: Date, estimatedIDs: Set<UUID>, links: [UUID: LoopMealLink],
                                   loopEntries: [LoopCarbEntry]) -> Set<UUID> {
        let linked = Set(links.values.flatMap(\.carbSyncIDs).compactMap(UUID.init(uuidString:)))
        return Set(loopEntries
            .filter { estimatedIDs.contains($0.id) && !linked.contains($0.id) && $0.grams > 0
                && abs($0.date.timeIntervalSince(mealDate)) <= LateMealPolicy.sameMealWindow }
            .map(\.id))
    }

    /// Entrées de Loop illisibles : on ne peut pas savoir si une estimation de l'app s'y trouve. Rien n'est ajouté (un doublon
    /// de glucides est le risque), le repas est gardé sans dose. Aucune insuline.
    static func unreadableDecision(carbs: Double) -> LateMealDecision {
        guard carbs.isFinite, carbs > 0 else { return LateMealPolicy.decide(mealDate: Date(), carbs: carbs, references: []) }
        return LateMealDecision(action: .addWithoutDose, carbsToSend: nil, carbsInLoop: nil,
                                message: "Loop est illisible : impossible de vérifier les glucides estimés déjà présents. Repas gardé dans l'historique, sans dose : aucun glucide n'est envoyé à Loop (pas de doublon), aucune insuline. Ajoute-les dans l'onglet Loop si besoin.")
    }

    struct Outcome: Equatable {
        /// Vrai si l'éditeur peut enregistrer le repas.
        var accepted: Bool
        var message: String
    }

    /// Applique la décision. `replaceCarbs` remplace l'entrée estimée du repas automatique (même mécanisme que
    /// `saveEnteredAutomaticMealCarbs`). Remplacement refusé par Loop : le repas est gardé, réservé (aucun envoi, donc
    /// aucun doublon) et le message le dit. Les ajouts passent par la reprise normale (`LoopMealImport`, bolus 0).
    @MainActor
    /// Résultat d'un remplacement : retirer d'abord toutes les estimations, écrire ensuite seulement si tout a été retiré.
    enum Replacement: Equatable {
        case saved(UUID?)
        case removalFailed
        case writeFailed
    }

    static let removalFailedMessage = "Repas non enregistré : estimation précédente impossible à retirer, réessayer."
    static let writeFailedMessage = "Les glucides n'ont pas pu être écrits dans Loop après le retrait des estimations : il manque des glucides dans Loop (situation prudente, aucune insuline ajoutée). Vérifie l'onglet Loop et ressaisis-les si besoin."

    /// L'estimation de l'épisode en cours n'est jamais retirée : elle est remplacée sur place par le chemin réservé de Loop
    /// (le lien de l'épisode vers l'entrée et la protection restent valides). Seules les AUTRES estimations sont retirées avant.
    static func idsToRemove(_ replaceIDs: Set<UUID>, episodeEstimateID: UUID?) -> [UUID] {
        replaceIDs.filter { $0 != episodeEstimateID }.sorted { $0.uuidString < $1.uuidString }
    }

    /// Retire TOUTES les estimations (aucune écriture si un retrait échoue), puis écrit la nouvelle entrée. Jamais de doublement.
    static func removeThenWrite(ids: [UUID], remove: (UUID) async -> Bool,
                                write: () async -> (saved: Bool, carbEntryID: UUID?)) async -> Replacement {
        for id in ids {
            if !(await remove(id)) { return .removalFailed }
        }
        let result = await write()
        return result.saved ? .saved(result.carbEntryID) : .writeFailed
    }

    static func apply(_ decision: LateMealDecision, meal: inout Meal,
                      replaceCarbs: (Double) async -> (saved: Bool, carbEntryID: UUID?)) async -> Outcome {
        await apply(decision, meal: &meal) { carbs in
            let r = await replaceCarbs(carbs)
            return r.saved ? .saved(r.carbEntryID) : .writeFailed
        }
    }

    static func apply(_ decision: LateMealDecision, meal: inout Meal,
                      replace: (Double) async -> Replacement) async -> Outcome {
        switch decision.action {
        case .rejected:
            return Outcome(accepted: false, message: decision.message)
        case .addWithoutDose:
            meal.loopWithoutDose = true
            return Outcome(accepted: true, message: decision.message)
        case .add:
            meal.loopWithoutDose = nil
            return Outcome(accepted: true, message: decision.message)
        case .replaceEstimatedCarbs:
            meal.loopWithoutDose = nil
            guard let carbs = decision.carbsToSend else {
                LoopMealLog.insert(meal.id)
                return Outcome(accepted: true, message: decision.message)
            }
            let replaced = await replace(carbs)
            if replaced == .removalFailed { return Outcome(accepted: false, message: removalFailedMessage) }
            LoopMealLog.insert(meal.id)
            if replaced == .writeFailed {
                return Outcome(accepted: true, message: writeFailedMessage)
            }
            guard case .saved(let savedID) = replaced, let id = savedID else {
                // Écriture annoncée sans identifiant : incertain. Le repas reste réservé (aucun renvoi, donc aucun doublon) mais sans lien.
                return Outcome(accepted: true,
                               message: "Loop a répondu sans confirmer l'entrée de glucides : le repas est gardé dans le journal et rien n'est renvoyé. Vérifie les glucides dans l'onglet Loop (Glucides actifs). Aucune insuline n'est envoyée.")
            }
            LoopMealLog.link(meal: meal.id, LoopMealLink(carbSyncIDs: [id.uuidString], sentCarbs: carbs, sentDate: meal.date))
            return Outcome(accepted: true, message: decision.message)
        }
    }
}
