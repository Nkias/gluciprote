// Page « Objectifs » : lipides, saturées, fibres, temps dans la cible, temps sous 70 et calories.
// Chaque ligne se rétablit à la constante nommée de NutritionGoals (ou à nil pour les valeurs imposées).
import SwiftUI

struct GoalSettingsView: View {
    var body: some View {
        SettingsPage(title: "Objectifs") {
            FatGoalSection()
            SatFatGoalSection()
            FiberGoalSection()
            TimeInRangeGoalSection()
            TimeBelowGoalSection()
            CalorieGoalSection()
        }
    }

    /// Résumé affiché sur la ligne du menu Réglages.
    static func summary(_ settings: Settings) -> String {
        "Lipides, fibres, calories"
    }
}

/// Bouton commun à chaque section.
private struct ResetGoalButton: View {
    let action: () -> Void

    var body: some View {
        Button("Rétablir la valeur par défaut", action: action)
    }
}

private struct FatGoalSection: View {
    @Environment(Store.self) private var store

    private var computed: Double { NutritionGoals.fatMax(store.settings, now: Date()) }
    private var usesGrams: Bool { store.settings.fatGoalGrams != nil }

    private var modeBinding: Binding<Int> {
        Binding(
            get: { usesGrams ? 1 : 0 },
            set: { store.settings.fatGoalGrams = $0 == 1 ? computed.rounded() : nil }
        )
    }

    private var gramsBinding: Binding<Double> {
        Binding(get: { store.settings.fatGoalGrams ?? 0 }, set: { store.settings.fatGoalGrams = $0 })
    }

    private var modePicker: some View {
        Picker("Exprimer en", selection: modeBinding) {
            Text("% des calories").tag(0)
            Text("Grammes").tag(1)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var valueRow: some View {
        if usesGrams {
            NumberRow(title: "Lipides max par jour", value: gramsBinding, unit: "g")
        } else {
            @Bindable var store = store
            NumberRow(title: "Lipides, part des calories", value: $store.settings.fatGoalPercent, unit: "%")
        }
    }

    var body: some View {
        Section {
            modePicker
            valueRow
            LabeledContent("Valeur calculée", value: "\(computed.fr(0)) g / jour")
            ResetGoalButton {
                store.settings.fatGoalPercent = NutritionGoals.defaultFatPercent
                store.settings.fatGoalGrams = nil
            }
        } header: {
            Text("Lipides")
        } footer: {
            Text("Par défaut \(NutritionGoals.defaultFatPercent.fr(0)) % des calories du jour, soit calories × % ÷ 9. Sans calories connues, la limite est de \(NutritionGoals.fatGramsWithoutProfile.fr(0)) g.")
        }
    }
}

private struct SatFatGoalSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Saturées, part des calories", value: $store.settings.satFatPercent, unit: "%")
            LabeledContent("Valeur calculée",
                           value: "\(NutritionGoals.satFatMax(store.settings, now: Date()).fr(0)) g / jour")
            ResetGoalButton { store.settings.satFatPercent = NutritionGoals.defaultSatFatPercent }
        } header: {
            Text("Graisses saturées")
        } footer: {
            Text("Par défaut \(NutritionGoals.defaultSatFatPercent.fr(0)) % des calories du jour.")
        }
    }
}

private struct FiberGoalSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Fibres par jour", value: $store.settings.fiberGoal, unit: "g")
            ResetGoalButton { store.settings.fiberGoal = NutritionGoals.defaultFiberGrams }
        } header: {
            Text("Fibres")
        } footer: {
            Text("Par défaut \(NutritionGoals.defaultFiberGrams.fr(0)) g.")
        }
    }
}

private struct TimeInRangeGoalSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Temps dans la cible, min.", value: $store.settings.timeInRangeGoal, unit: "%")
            ResetGoalButton { store.settings.timeInRangeGoal = NutritionGoals.defaultTimeInRangePercent }
        } header: {
            Text("Temps dans la cible")
        } footer: {
            Text("Par défaut \(NutritionGoals.defaultTimeInRangePercent.fr(0)) % du temps.")
        }
    }
}

private struct TimeBelowGoalSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Temps sous 70, max.", value: $store.settings.timeBelowMax, unit: "%")
            ResetGoalButton { store.settings.timeBelowMax = NutritionGoals.defaultTimeBelowPercent }
        } header: {
            Text("Temps sous 70 mg/dL")
        } footer: {
            Text("Par défaut \(NutritionGoals.defaultTimeBelowPercent.fr(0)) % du temps.")
        }
    }
}

private struct CalorieGoalSection: View {
    @Environment(Store.self) private var store

    private var calculated: Double? { store.settings.energyNeeds(now: Date())?.goal }
    private var imposed: Bool { store.settings.calorieGoalOverride != nil }

    private var imposedBinding: Binding<Bool> {
        Binding(
            get: { imposed },
            set: { store.settings.calorieGoalOverride = $0 ? (calculated ?? 2000).rounded() : nil }
        )
    }

    private var valueBinding: Binding<Double> {
        Binding(get: { store.settings.calorieGoalOverride ?? 0 }, set: { store.settings.calorieGoalOverride = $0 })
    }

    private var calculatedText: String {
        calculated.map { "\($0.fr(0)) kcal / jour" } ?? "Profil incomplet"
    }

    var body: some View {
        Section {
            LabeledContent("Calcul d'après le profil", value: calculatedText)
            Toggle("Imposer une valeur", isOn: imposedBinding)
            if imposed {
                NumberRow(title: "Calories par jour", value: valueBinding, unit: "kcal")
            }
            ResetGoalButton { store.settings.calorieGoalOverride = nil }
        } header: {
            Text("Calories")
        } footer: {
            Text("Par défaut, les calories viennent du calcul d'après ton profil (poids, taille, âge, activité et objectif de poids).")
        }
    }
}
