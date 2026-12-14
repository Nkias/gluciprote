// Dashboard de Gluciprote seule, suite : nutriments, équilibre de l'assiette, temps dans la cible et activité (Santé).
// Jour : total du jour. Autres périodes : moyenne par jour avec repas. Valeur inconnue : « — », jamais 0.
import SwiftUI

struct DashboardFoodDetails: View {
    @Environment(Store.self) private var store
    let period: DashboardPeriod
    let now: Date
    @State private var activity: DayActivity?

    private static let dash = "—"

    private var settings: Settings { store.settings }
    private var facts: DashboardFoodFacts {
        DashboardFoodFacts.make(period: period, now: now, calendar: .current, meals: store.meals)
    }
    private var suffix: String { period == .day ? "" : " (moyenne par jour)" }

    var body: some View {
        let facts = facts
        nutrientsSection(facts)
        plateSection(facts)
        rangeSection
        activitySection
    }

    // MARK: Nutriments

    private func nutrientsSection(_ facts: DashboardFoodFacts) -> some View {
        Section {
            row("Protéines", facts.protein, unit: "g", digits: 0)
            row("Glucides", facts.carbs, unit: "g", digits: 0)
            row("Lipides", facts.fat, unit: "g", digits: 0)
            row("Fibres", facts.fiber, unit: "g", digits: 0)
        } header: {
            Text("Nutriments · \(period.label)\(suffix)")
        }
    }

    // MARK: Assiette

    private func plateSection(_ facts: DashboardFoodFacts) -> some View {
        Section {
            row("Viande, poisson, œufs", facts.meat, unit: "g", digits: 0, goal: settings.meatGoal)
            row("Laitages", facts.dairy, unit: "portions", digits: 1, goal: settings.dairyMax)
            row("Fromage", facts.cheese, unit: "portions", digits: 1, goal: settings.cheeseMax)
            row("Fruits", facts.fruit, unit: "portions", digits: 1, goal: settings.fruitMax)
            row("Légumes", facts.vegetables, unit: "portions", digits: 1, goal: settings.vegetableMax)
            row("Sel", facts.salt, unit: "g", digits: 1, goal: settings.saltMax)
        } header: {
            Text("Équilibre de l'assiette · \(period.label)\(suffix)")
        }
    }

    private func row(_ title: String, _ value: Double?, unit: String, digits: Int, goal: Double? = nil) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(value.map { "\($0.fr(digits)) \(unit)" } ?? Self.dash)
                if let goal { Text("repère \(goal.fr(digits)) \(unit)").font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Temps dans la cible

    private var rangeSection: some View {
        let summary = DashboardSummary.make(period: period, now: now, calendar: .current, glucose: store.glucoseReadings,
                                            deliveries: [], meals: store.meals, settings: settings)
        return Section {
            LabeledContent("Temps dans la cible", value: summary.timeInRange.map { "\($0.fr(0)) %" } ?? Self.dash)
        } header: {
            Text("Glycémie · \(period.label)")
        }
    }

    // MARK: Activité (Santé)

    private var activitySection: some View {
        Section {
            LabeledContent("Pas", value: shown?.steps.fr(0) ?? Self.dash)
            LabeledContent("Énergie active", value: shown.map { "\($0.activeKcal.fr(0)) kcal" } ?? Self.dash)
            LabeledContent("Séances", value: shown.map { "\($0.workouts.count)" } ?? Self.dash)
        } header: {
            Text("Activité · aujourd'hui")
        } footer: {
            Text("Lue dans Santé. « — » sans autorisation ou sans donnée.")
        }
        .task(id: settings.readEnabled) { await loadActivity() }
    }

    /// L'activité du jour, nil si la lecture est coupée, refusée ou vide.
    private var shown: DayActivity? {
        guard settings.readEnabled, let activity, !activity.isEmpty else { return nil }
        return activity
    }

    private func loadActivity() async {
        guard settings.readEnabled else { activity = nil; return }
        activity = await HealthActivity().day(now)
    }
}
