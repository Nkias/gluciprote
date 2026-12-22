// Écran Repas : totaux du jour (sorti de MealView.swift).
import SwiftUI
import UserNotifications

/// Totaux du jour en haut de l'écran Repas : journée, repas déjà pris et repas en cours.
struct TodaySummary: View {
    @Environment(Store.self) private var store
    @Environment(AppNavigation.self) private var navigation
    let currentCarbs: Double
    let currentProtein: Double
    let currentKcal: Double
    let currentMoment: MealMoment

    var body: some View {
        let meals = store.meals(on: .now)
        let day = DayTotals(meals: meals)
        let goal = store.settings.proteinGoal
        let hasCurrent = currentCarbs > 0 || currentProtein > 0
        let carbs = day.carbs + currentCarbs
        let protein = day.protein + currentProtein
        let status = ProteinStatus(protein: protein, goal: goal)
        let kcal = day.kcal + currentKcal
        let kcalGoal = NutritionGoals.calorieGoal(store.settings, now: .now)

        Section {
            HStack(alignment: .top) {
                RingStat(value: "\(carbs.fr()) g", caption: "Glucides", progress: nil, color: Theme.carbs, track: Theme.carbsSoft)
                RingStat(
                    value: "\(protein.fr(0)) g",
                    caption: "sur \(goal.fr(0)) g",
                    progress: goal > 0 ? protein / goal : nil,
                    color: status.isAboveGoal ? Theme.warning : Theme.protein,
                    track: Theme.proteinSoft
                )
                RingStat(
                    value: kcal.fr(0),
                    caption: kcalGoal.map { "sur \($0.fr(0)) kcal" } ?? "kcal",
                    progress: kcalGoal.map { kcal / $0 },
                    color: kcalGoal.map { kcal > $0 ? Theme.warning : Theme.kcal } ?? Theme.kcal,
                    track: Theme.kcalSoft,
                    icon: .eaten
                )
            }
            .padding(.vertical, 8)

            ForEach(MealMoment.allCases) { moment in
                let momentMeals = meals.filter { $0.resolvedMoment == moment }
                if let first = momentMeals.first {
                    let totals = DayTotals(meals: momentMeals)
                    // Touché : ouvre Journée sur ce moment pour modifier les repas.
                    Button {
                        navigation.showInDay(first)
                    } label: {
                        HStack {
                            MomentLine(
                                title: moment.title,
                                carbs: totals.carbs,
                                protein: totals.protein,
                                highlighted: false
                            )
                            Image(systemName: "chevron.right")
                                .font(.footnote.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                }
            }

            if hasCurrent {
                MomentLine(
                    title: "\(currentMoment.emoji) Ce repas (en cours)",
                    carbs: currentCarbs,
                    protein: currentProtein,
                    highlighted: true
                )
            } else if meals.isEmpty {
                Text("Aucun repas enregistré aujourd'hui.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Aujourd'hui")
        } footer: {
            if hasCurrent {
                Text("Les totaux incluent le repas en cours, pas encore enregistré.")
            }
        }
    }
}

struct TotalTile: View {
    let title: String
    let value: String
    let detail: String?
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title.bold())
                .monospacedDigit()
                .foregroundStyle(color)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Ligne « ☕️ Petit-déjeuner   45 g glucides · 12 g protéines ».
struct MomentLine: View {
    let title: String
    let carbs: Double
    let protein: Double
    let highlighted: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(highlighted ? Font.subheadline.bold() : Font.subheadline)
            Spacer()
            Text("\(carbs.fr()) g gluc. · \(protein.fr(0)) g prot.")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(highlighted ? Color.accentColor : Color.secondary)
        }
    }
}

extension Binding where Value == Double {
    /// Quantité enregistrée (grammes ou nombre) telle qu'elle se saisit : en cl pour une boisson.
    func displayed(for food: Food, mode: QuantityMode) -> Binding<Double> {
        Binding(get: { food.displayQuantity(wrappedValue, mode) },
                set: { wrappedValue = food.storedQuantity($0, mode) })
    }
}

extension Binding where Value == Double? {
    /// Poids facultatif (portion, poids d'une unité) tel qu'il se saisit : en cl pour une boisson.
    func displayed(for food: Food) -> Binding<Double?> {
        Binding(get: { wrappedValue.map { food.displayQuantity($0, .grams) } },
                set: { wrappedValue = $0.map { food.storedQuantity($0, .grams) } })
    }
}
