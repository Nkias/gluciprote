// Écran Repas : bolus Normal, Duo ou Carré (V104, décisions de conception).
import SwiftUI

public enum MealSplitChoice: String, Sendable {
    case normal, duo, square
    /// Remplacé seulement par le banc de pile.
    nonisolated(unsafe) public static var initial = MealSplitChoice.normal
    static let squareMinutesKey = "glucoprot.meal.squareMinutes"
    /// Dernière durée utilisée, 45 min la première fois.
    static func squareMinutes(stored: Int?) -> Int { min(max(stored ?? 45, 45), 180) }
}

/// Ce que Loop répond avant de lancer un duo ou un carré.
public struct SplitMealCheck: Equatable, Sendable {
    public var refusal: String?
    public var summary: String?
    public var warning: String?
    public var authReason: String
    /// Compteur de « Annuler tous les bolus » à l'instant du contrôle.
    public var generation = 0
    public init(refusal: String? = nil, summary: String? = nil, warning: String? = nil, authReason: String = "") {
        self.refusal = refusal; self.summary = summary; self.warning = warning; self.authReason = authReason
    }
}

struct MealSplitPicker: View {
    @Binding var choice: MealSplitChoice
    @Binding var minutes: Int
    let units: Double
    let carbs: Double
    let bridge: any GlucoprotLoopBridge
    @State private var check: SplitMealCheck?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Type de bolus", selection: $choice) {
                Text("Normal").tag(MealSplitChoice.normal)
                Text("Duo").tag(MealSplitChoice.duo)
                Text("Carré").tag(MealSplitChoice.square)
            }
            .pickerStyle(.segmented)
            if choice == .square {
                Stepper("Durée : \(minutes) min", value: $minutes, in: 45...180, step: 15)
                    .font(.subheadline)
            }
            if choice != .normal, let check {
                if let summary = check.summary { Text(summary).font(.footnote).foregroundStyle(.secondary) }
                if let warning = check.warning { Text(warning).font(.footnote).foregroundStyle(.orange) }
                if let refusal = check.refusal { Text(refusal).font(.footnote).foregroundStyle(Theme.danger) }
            }
        }
        .task(id: "\(choice.rawValue)|\(units)|\(carbs)|\(minutes)") {
            check = nil
            guard choice != .normal else { return }
            while !Task.isCancelled {
                let fresh = await bridge.splitMealCheck(choice: choice, units: units, carbs: carbs,
                                                        durationMinutes: minutes, since: nil)
                guard !Task.isCancelled else { return }
                check = fresh
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

extension MealView {
    /// Le sélecteur n'existe que si « Enregistrer » ou « Faire le bolus avec Loop » enverrait une dose par la pompe.
    var splitOffered: Bool {
        store.settings.tracksGlucose && loop != nil && usesPump && !items.isEmpty && !result.isWithheld && chosenBolus > 0
    }
    var splitChosen: MealSplitChoice { splitOffered ? mealSplit : .normal }

    /// Face ID, puis repas gardé et glucides écrits dans Loop, puis plan. Aucun envoi avant la prévision avec ce repas.
    func launchSplitMeal(_ choice: MealSplitChoice, units: Double, bridge: any GlucoprotLoopBridge) {
        let carbs = totalCarbs, foodType = moment.emoji, minutes = squareMinutes
        let token = draftToken, draftID = pendingDraftID
        let tapped = Date.now
        sending = true
        // Dès l'appui : rien d'automatique ne part avant le lancement du plan (ou l'abandon).
        bridge.enteredMealCountdown(began: true)
        Task { @MainActor in
            defer {
                // Un délai de 12 s démarré entre-temps (dose en attente) garde sa suspension.
                if enteredDelivery.seconds == nil { bridge.enteredMealCountdown(began: false) }
            }
            func abandon(_ text: String) {
                sending = false
                if let draftID { store.releaseDraft(draftID) }
                MealStepJournal.record("save.split.exit", detail: text)
                saveExitMessage = text
            }
            func check() async -> SplitMealCheck {
                await bridge.splitMealCheck(choice: choice, units: units, carbs: carbs, durationMinutes: minutes, since: tapped)
            }
            let first = await check()
            if let refusal = first.refusal { return abandon(refusal) }
            if let failure = await bridge.authenticateSplitMeal(first.authReason) { return abandon(failure) }
            // Revérifié juste après Face ID, avant d'écrire quoi que ce soit.
            let second = await check()
            if let refusal = second.refusal { return abandon(refusal) }
            guard second.generation == first.generation else {
                return abandon("Tous les bolus ont été annulés entre-temps : rien n'est lancé.")
            }
            guard draftToken == token, totalCarbs == carbs else {
                return abandon("Le repas a changé pendant l'identification : rien n'est parti. Vérifie-le puis recommence.")
            }
            let date = Date.now
            let mealID = UUID()
            enteredDelivery.splitLaunchRunning = true
            EnteredMealDelivery.splitLaunch = mealID
            defer {
                EnteredMealDelivery.splitLaunch = nil
                enteredDelivery.splitLaunchRunning = false
                sending = false
            }
            // Repas gardé d'abord (brouillon vidé) : une relance ne le fait pas saisir deux fois.
            saveMeal(bolus: 0, date: date, injectedByPump: true, id: mealID, automaticPath: true)
            showingSaved = false
            // Toujours occupé jusqu'au résultat : pas d'autre saisie envoyée pendant le lancement.
            sending = true
            guard let meal = store.meals.first(where: { $0.id == mealID }) else { return }
            guard await EnteredMealCarbs.sendAfterAdmission(meal: meal, carbs: carbs, foodType: foodType, bridge: bridge) else {
                // Libéré : la reprise renverra les glucides, avec un bolus de 0.
                store.markLoopDoseCancelled(mealID)
                enteredDelivery.message = "Aucune insuline envoyée : les glucides n'ont pas pu être enregistrés dans Loop. Le repas est gardé dans Journée et ses glucides seront renvoyés."
                return
            }
            if let refusal = await bridge.startSplitMeal(choice: choice, units: units, durationMinutes: minutes,
                                                         requestID: mealID, since: tapped, generation: first.generation) {
                store.markLoopDoseCancelled(mealID, releaseCarbs: false)
                enteredDelivery.message = EnteredMealPolicy.noInsulinText(reason: refusal)
                return
            }
            if choice == .square { UserDefaults.standard.set(minutes, forKey: MealSplitChoice.squareMinutesKey) }
            let name = choice == .square ? "Bolus carré" : "Bolus duo"
            enteredDelivery.message = "\(name) de \(EnteredMealPolicy.deliveryText(units, digits: 2)) lancé. Le premier envoi part dès que Loop a recalculé sa prévision avec ce repas ; si elle reste sous 70 mg/dL, Loop te demande de valider."
        }
    }
}
