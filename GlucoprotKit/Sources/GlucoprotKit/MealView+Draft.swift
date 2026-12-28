// Écran Repas : modèles, brouillon et remise à zéro (sorti de MealView.swift).
import SwiftUI
import UserNotifications

extension MealView {
    func refreshInsulinOnBoard() {
        guard let loop else {
            activeReading = ActiveInsulinReading(value: ActiveInsulin.estimate(store: store), fromLoop: nil)
            return
        }
        Task {
            activeReading = await ActiveInsulin.currentReading(store: store, loop: loop)
            insulinUnknownSince = insulinUnknown ? insulinUnknownSince ?? .now : nil
        }
    }

    func saveTemplate() {
        let name = templateName.trimmingCharacters(in: .whitespaces)
        let template = MealTemplate(
            name: name.isEmpty ? moment.label : name,
            moment: moment,
            entries: items.map { MealTemplate.Entry(foodID: $0.food.id, quantity: $0.quantity, mode: $0.mode) },
            kind: .favorite
        )
        store.templates.append(template)
        templateSaved = true
    }

    func takePendingMeal() {
        guard let pending = navigation.pendingMeal else { return }
        navigation.pendingMeal = nil
        // Brouillon déjà validé et enregistré (ou effacé) : jamais deux fois le même repas.
        if let draftID = pending.draftID, !store.isLiveDraft(draftID) { return }
        // Repas préparé (onglet Préparer) sur un repas en cours : on demande, jamais d'addition sans le dire.
        // Un plat de Conseils s'ajoute, comme avant.
        if pending.draftID != nil && !items.isEmpty {
            replacingWith = pending
        } else {
            load(pending)
        }
    }

    func load(_ pending: PendingMeal) {
        items += pending.lines.map { DraftItem(food: $0.food, quantity: $0.quantity, mode: $0.mode) }
        moment = pending.moment
        momentIsManual = true
        if let draftID = pending.draftID {
            pendingDraftID = draftID
            doneBolus = nil
            resugar = false
        }
    }

    /// Aliments d'une photo reconnue : ajoutés d'office au repas, ou à la place de ceux du même plat.
    func applyPlate(_ plate: PlateApplication) {
        let added = plate.lines.map { DraftItem(food: $0.food, quantity: $0.quantity, mode: $0.mode) }
        let removed = plateBuffer.apply(plate.kind, photos: plate.photos, estimate: plate.estimate, newIDs: added.map(\.id))
        items.removeAll { removed.contains($0.id) }
        items += added
        platePhotos = plateBuffer.photos
        plateEstimate = plateBuffer.estimate
        MealStepJournal.record("photo.applied", detail: "\(plate.kind == .sameDish ? "même plat" : "autre plat"), \(added.count) aliments")
    }

    /// Changement de contenu du repas (aliments, quantités), pour réécrire le brouillon.
    var draftToken: [String] { items.map { "\($0.id)|\($0.food.id)|\($0.quantity)|\($0.mode.rawValue)" } + ["\(platePhotos.count)"] }

    /// Brouillon écrit sur disque à chaque ajout ; tant que le précédent n'est pas repris, rien n'est écrit.
    func writeDraft() {
        guard draftReady else { return }
        MealDraftStore.write(MealDraftSnapshot(
            savedAt: .now, entries: items.map { .init(food: $0.food, quantity: $0.quantity, mode: $0.mode) },
            moment: moment, platePhotos: platePhotos, plateEstimate: plateEstimate,
            dishes: plateBuffer.draft(itemIDs: items.map(\.id))))
    }

    /// Au lancement : reprend le repas reconnu mais pas enregistré, avec un rappel s'il est ancien.
    func restoreDraft() {
        guard !draftReady else { return }
        if items.isEmpty, let draft = MealDraftStore.read() {
            items = draft.entries.map { DraftItem(food: $0.food, quantity: $0.quantity, mode: $0.mode) }
            if let draftMoment = draft.moment { moment = draftMoment; momentIsManual = true }
            platePhotos = draft.platePhotos
            plateEstimate = draft.plateEstimate
            plateBuffer = PlateMealBuffer(draft: draft.dishes, photos: draft.platePhotos, itemIDs: items.map(\.id))
            draftReminder = MealDraftStore.reminder(for: draft)
            MealStepJournal.record("draft.restored", detail: "\(draft.entries.count) aliments, \(draftReminder == nil ? "récent" : "ancien")")
        }
        draftReady = true
    }

    func reset() {
        keyboardFocused = false
        items = []
        platePhotos = []
        plateEstimate = nil
        plateBuffer = PlateMealBuffer()
        pendingDraftID = nil
        glucose = nil
        glucoseEntry.cancel()
        glucoseFromSensor = false
        glucoseIsManual = false
        resugar = false
        doneBolus = nil
        mealSplit = .normal
        bolusRoute = bolusRoute.afterSave
        moment = .suggested(for: .now)
        momentIsManual = false
        fillGlucoseFromSensor()
    }

    /// Recale le moment sur l'heure, sauf s'il a été choisi à la main ou si un repas
    /// est en cours de saisie (il ne doit pas changer sous les yeux).
    func refreshMoment() {
        guard !momentIsManual, items.isEmpty else { return }
        let suggested = MealMoment.suggested(for: .now)
        if moment != suggested { moment = suggested }
    }
}
