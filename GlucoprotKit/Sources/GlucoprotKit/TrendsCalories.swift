// Suivi : calories mangées (sorti de TrendsView.swift).
import Charts
import SwiftUI

// MARK: - Calories

struct CaloriesTrend: View {
    @Environment(Store.self) private var store
    @State private var period = Period.week
    @State private var anchor = Date.now

    enum Period: String, CaseIterable, Identifiable {
        case day, week, month

        var id: String { rawValue }

        var label: String {
            switch self {
            case .day: "Jour"
            case .week: "7 jours"
            case .month: "Mois"
            }
        }

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            }
        }
    }

    /// Calories d'un moment de repas sur une journée (plusieurs repas au même moment sont additionnés).
    struct MomentKcal: Identifiable {
        let day: Date
        let moment: MealMoment
        let kcal: Double
        var id: String { "\(day.timeIntervalSince1970)-\(moment.rawValue)" }
    }

    /// Une couleur par moment, dans l'ordre de la journée.
    private static let momentColors: [Color] = [0xF2B867, 0x7FC8A9, 0x3C9C93, 0xE58A5E, 0x8B85E0, 0xC77BA0].map { Color(UIColor(hex: $0)) }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        switch period {
        case .day:
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        case .week:
            let last = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year()).capitalized
        }
    }

    private var meals: [Meal] {
        store.meals.filter { interval.contains($0.date) }
    }

    /// Calories par jour et par moment, triées pour empiler les barres dans l'ordre de la journée.
    private func momentKcals(_ meals: [Meal]) -> [MomentKcal] {
        let order = MealMoment.allCases
        return Dictionary(grouping: meals) { MealKey(day: calendar.startOfDay(for: $0.date), moment: $0.resolvedMoment) }
            .map { MomentKcal(day: $0.key.day, moment: $0.key.moment, kcal: $0.value.reduce(0) { $0 + $1.kcal }) }
            .sorted {
                $0.day != $1.day
                    ? $0.day < $1.day
                    : (order.firstIndex(of: $0.moment) ?? 0) < (order.firstIndex(of: $1.moment) ?? 0)
            }
    }

    private struct MealKey: Hashable {
        let day: Date
        let moment: MealMoment
    }

    var body: some View {
        let goal = NutritionGoals.calorieGoal(store.settings, now: .now)
        let meals = meals
        let entries = momentKcals(meals)
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                summary(meals, goal: goal)

                Group {
                    if period == .day {
                        dayChart(entries)
                    } else {
                        periodChart(entries, goal: goal, basal: store.settings.energyNeeds?.basal)
                    }
                }
                .frame(height: 220)
                .overlay {
                    if entries.isEmpty {
                        Text("Aucun repas sur cette période")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        Section {
            PeriodNavigator(
                period: $period,
                label: \.label,
                title: title,
                canGoForward: !interval.contains(.now),
                move: { anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor }
            )

            card
            .padding(.vertical, 4)
        } header: {
            TrendExportHeader(rubric: .calories) {
                TrendExportContent(
                    periodLabel: title, days: period == .day ? 1 : (period == .week ? 7 : 30), chart: AnyView(card),
                    table: TrendTable(headers: ["Jour", "Moment", "Calories (kcal)"],
                                      rows: entries.map { [TrendCSV.day($0.day), $0.moment.label, $0.kcal.fr(0)] }))
            } title: {
                IconTitle(title: "Calories par repas et par jour", icon: .eaten)
            }
        } footer: {
            Text(period == .day
                 ? "Une barre par moment de la journée. Les calories sont enregistrées avec chaque repas."
                 : "Chaque barre est une journée, découpée par repas. Trait orange : objectif du profil. Trait rouge : métabolisme de base, les calories brûlées au repos (Configuration › Mon profil).")
        }
    }

    /// Une barre par moment de la journée affichée, avec ses calories.
    private func dayChart(_ entries: [MomentKcal]) -> some View {
        Chart(entries) { entry in
            BarMark(
                x: .value("Repas", entry.moment.label),
                y: .value("Calories", entry.kcal)
            )
            .foregroundStyle(by: .value("Moment", entry.moment.label))
            .annotation(position: .top) {
                Text("\(entry.kcal.fr(0))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .chartForegroundStyleScale(domain: MealMoment.allCases.map(\.label), range: Self.momentColors)
        .chartLegend(.hidden)
        .chartYAxisLabel("kcal")
    }

    /// Une barre empilée par jour : chaque couleur est un moment de repas.
    private func periodChart(_ entries: [MomentKcal], goal: Double?, basal: Double?) -> some View {
        Chart {
            // Métabolisme de base en rouge : l'objectif ne descend jamais en dessous.
            if let basal {
                RuleMark(y: .value("Métabolisme de base", basal))
                    .foregroundStyle(Theme.danger)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    .annotation(position: .bottom, alignment: .trailing) {
                        Text("Métabolisme de base \(basal.fr(0))").font(.caption2).foregroundStyle(Theme.danger)
                    }
            }
            if let goal {
                RuleMark(y: .value("Objectif", goal))
                    .foregroundStyle(.orange)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("\(goal.fr(0)) kcal").font(.caption2).foregroundStyle(.orange)
                    }
            }
            ForEach(entries) { entry in
                BarMark(
                    x: .value("Jour", entry.day, unit: .day),
                    y: .value("Calories", entry.kcal)
                )
                .foregroundStyle(by: .value("Moment", entry.moment.label))
            }
        }
        .chartForegroundStyleScale(domain: MealMoment.allCases.map(\.label), range: Self.momentColors)
        .chartXScale(domain: interval.start...interval.end)
        .chartXAxis {
            if period == .week {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).day())
                }
            } else {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
        }
        .chartYAxisLabel("kcal")
        .chartLegend(position: .bottom)
    }

    @ViewBuilder
    private func summary(_ meals: [Meal], goal: Double?) -> some View {
        if !meals.isEmpty {
            let byDay = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }
            let dailyTotals = byDay.values.map { $0.reduce(0) { $0 + $1.kcal } }
            let unknown = meals.contains { $0.hasUnknownKcal }
            HStack(spacing: 8) {
                if period == .day {
                    let total = dailyTotals.first ?? 0
                    StatTile(
                        title: "Total",
                        value: "\(unknown ? "≥ " : "")\(total.fr(0))",
                        detail: "kcal",
                        foreground: Theme.kcal,
                        background: Theme.kcalSoft,
                        icon: .eaten
                    )
                    if let goal {
                        StatTile(
                            title: "Objectif",
                            value: goal.fr(0),
                            detail: total > goal * 1.05 ? "dépassé" : "encore \(max(0, goal - total).fr(0))",
                            foreground: total > goal * 1.05 ? Theme.warning : Theme.neutral,
                            background: total > goal * 1.05 ? Theme.warningSoft : Theme.neutralSoft
                        )
                    }
                } else {
                    let average = dailyTotals.reduce(0, +) / Double(dailyTotals.count)
                    StatTile(
                        title: "Moyenne par jour",
                        value: average.fr(0),
                        detail: "sur \(dailyTotals.count) jour\(dailyTotals.count > 1 ? "s" : "")",
                        foreground: Theme.kcal,
                        background: Theme.kcalSoft,
                        icon: .eaten
                    )
                    if let goal {
                        // Même seuil que l'onglet Journée : au-delà de l'objectif + 5 %.
                        let above = dailyTotals.filter { $0 > goal * 1.05 }.count
                        StatTile(
                            title: "Au-dessus",
                            value: "\(above) j",
                            detail: "objectif \(goal.fr(0))",
                            foreground: above > 0 ? Theme.warning : Theme.neutral,
                            background: above > 0 ? Theme.warningSoft : Theme.neutralSoft
                        )
                    }
                }
            }
            if unknown {
                Text("Certains aliments n'ont pas de calories connues : les totaux sont des minimums.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
