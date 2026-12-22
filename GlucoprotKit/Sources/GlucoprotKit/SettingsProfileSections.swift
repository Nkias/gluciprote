// Réglages : protéines, repères et poids (sorti de SettingsView.swift).
import SwiftUI
import ActivityKit

struct ProteinSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Apport conseillé par jour", value: $store.settings.proteinGoal, unit: "g")
        } header: {
            Text("Protéines")
        } footer: {
            Text("Valeur donnée par ta diététicienne. L'onglet Journée signale quand tu la dépasses de plus de 10 %.")
        }
    }
}

struct GuidesSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Viande, poisson, œufs", value: $store.settings.meatGoal, unit: "g")
            NumberRow(title: "Produits laitiers, min.", value: $store.settings.dairyMin, unit: "portions")
            NumberRow(title: "Produits laitiers, max.", value: $store.settings.dairyMax, unit: "portions")
            NumberRow(title: "dont fromage, max.", value: $store.settings.cheeseMax, unit: "portion")
            NumberRow(title: "Fruits", value: $store.settings.fruitMax, unit: "portions")
            NumberRow(title: "Légumes ou pommes de terre", value: $store.settings.vegetableMax, unit: "portions")
            NumberRow(title: "Sel, max.", value: $store.settings.saltMax, unit: "g")
        } header: {
            Text("Repères par jour")
        } footer: {
            Text("Valeurs des fiches diététiques : 120 g de viande, poisson ou œufs ; 2 à 3 produits laitiers dont 1 fromage maximum ; 2 fruits ; 2 portions de légumes ou pommes de terre ; 6 g de sel maximum.")
        }
    }
}

/// Champ Poids : la pesée du jour n'est créée ou remplacée qu'à la validation (fin de saisie, page quittée),
/// jamais à chaque frappe, et seulement pour un poids changé et plausible (`WeightTrend.configurationWeight`).
struct WeightField: View {
    @Environment(Store.self) private var store
    @State private var text = ""
    /// Texte affiché au dernier rafraîchissement : on n'enregistre que ce que l'utilisatrice a changé.
    @State private var shown = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text("Poids")
            Spacer()
            TextField("0", text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .focused($focused)
                .onSubmit(commit)
            Text("kg")
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onDisappear(perform: commit)
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        // Pesée saisie dans Suivi ou relue de l'autre app : le champ suit, sauf pendant la saisie.
        .onChange(of: store.settings.weightKg) { if !focused { refresh() } }
    }

    private func commit() {
        if text != shown, let kg = WeightTrend.configurationWeight(text, current: store.settings.weightKg) {
            store.recordWeight(kg)
        }
        // Ligne sortie de l'écran pendant la saisie : on ne réécrit pas ce qui est en train d'être tapé.
        if !focused { refresh() }
    }

    private func refresh() {
        let kg = store.settings.weightKg
        text = kg > 0 ? kg.formatted(.number) : ""
        shown = text
    }
}

struct WeightSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Taille", value: $store.settings.heightCm, unit: "cm")
            // Un poids modifié ici devient la pesée du jour (remplacée si on le modifie encore aujourd'hui).
            WeightField()
            HStack {
                Text("Année de naissance")
                Spacer()
                TextField("ex. 1980", value: Binding(
                    get: { store.settings.birthYear > 0 ? store.settings.birthYear : nil },
                    set: { store.settings.birthYear = $0 ?? 0 }
                ), format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
            }
            Picker("Sexe", selection: $store.settings.sex) {
                Text("Non renseigné").tag(Sex?.none)
                ForEach(Sex.allCases) { Text($0.label).tag(Sex?.some($0)) }
            }
            Picker("Activité", selection: $store.settings.activity) {
                ForEach(ActivityLevel.allCases) { Text($0.label).tag($0) }
            }
            NumberRow(title: "Poids cible", value: $store.settings.targetWeightKg, unit: "kg")
            if store.settings.kgToLose > 0 {
                Picker("Calcul", selection: $store.settings.weightGoalMode) {
                    ForEach(WeightGoalMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if store.settings.kgToLose > 0 && store.settings.weightGoalMode == .date {
                DatePicker(
                    "Date visée",
                    selection: $store.settings.targetDate,
                    in: (Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)...,
                    displayedComponents: .date
                )
            } else {
                Picker(store.settings.kgToLose > 0 ? "Rythme" : "Objectif", selection: $store.settings.weightPlan) {
                    ForEach(WeightPlan.allCases) { Text($0.label).tag($0) }
                }
            }
            if let needs = store.settings.energyNeeds {
                LabeledContent("IMC", value: needs.bmi.fr(1))
                LabeledContent("Métabolisme de base", value: "\(needs.basal.fr(0)) kcal")
                LabeledContent("Pour garder ton poids", value: "\(needs.maintenance.fr(0)) kcal")
                WeightGoalSummary(needs: needs, kgToLose: store.settings.kgToLose)
                LabeledContent("Objectif par jour", value: "\(needs.goal.fr(0)) kcal")
                    .bold()
            }
            NavigationLink("En savoir plus sur ce calcul") {
                WeightGoalInfoView()
            }
        } header: {
            Text("Poids et calories")
        } footer: {
            Text("À titre indicatif : estimation (formule de Mifflin-St Jeor), à ajuster avec ta diététicienne. L'objectif ne descend jamais sous le métabolisme de base. Mets ton poids à jour quand il change. En mangeant moins de glucides, les doses d'insuline peuvent devoir baisser : parles-en à ton équipe médicale pour éviter les hypos.")
        }
    }
}

/// Basale : profil, rappel et saisies du jour.
struct BasalSettingsPage: View {
    var body: some View {
        SettingsPage(title: "Basale") { BasalSection() }
    }
}

/// Taille, poids et objectif de calories ; ouverte aussi depuis la carte Calories de Journée.
struct WeightSettingsPage: View {
    var body: some View {
        SettingsPage(title: "Taille, poids et calories") { WeightSection() }
    }
}
