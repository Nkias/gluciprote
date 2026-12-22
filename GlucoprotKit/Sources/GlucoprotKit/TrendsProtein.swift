// Suivi : protéines (sorti de TrendsView.swift).
import Charts
import SwiftUI

// MARK: - Protéines

struct ProteinTrend: View {
    @Environment(Store.self) private var store
    @State private var period = Period.month
    @State private var anchor = Date.now

    enum Period: String, CaseIterable, Identifiable {
        case month, year

        var id: String { rawValue }
        var label: String { self == .month ? "Mois" : "Année" }
        var component: Calendar.Component { self == .month ? .month : .year }
    }

    /// Total de protéines d'une journée ayant au moins un repas.
    struct DailyProtein: Identifiable {
        let day: Date
        let protein: Double
        var id: Date { day }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        period == .month
            ? anchor.formatted(.dateTime.month(.wide).year()).capitalized
            : anchor.formatted(.dateTime.year())
    }

    private var dailyProtein: [DailyProtein] {
        Dictionary(grouping: store.meals.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
            .map { DailyProtein(day: $0.key, protein: $0.value.reduce(0) { $0 + $1.protein }) }
            .sorted { $0.day < $1.day }
    }

    var body: some View {
        let goal = store.settings.proteinGoal
        let days = dailyProtein
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                if !days.isEmpty {
                    let average = days.reduce(0) { $0 + $1.protein } / Double(days.count)
                    let above = days.filter { $0.protein > goal * 1.1 }.count
                    HStack(spacing: 8) {
                        StatTile(
                            title: "Moyenne par jour",
                            value: "\(average.fr(0)) g",
                            detail: "sur \(days.count) jour\(days.count > 1 ? "s" : "")",
                            foreground: Theme.protein,
                            background: Theme.proteinSoft
                        )
                        StatTile(
                            title: "Au-delà",
                            value: "\(above) j",
                            detail: "\(goal.fr(0)) g + 10 %",
                            foreground: above > 0 ? Theme.warning : Theme.neutral,
                            background: above > 0 ? Theme.warningSoft : Theme.neutralSoft
                        )
                    }
                }

                Chart {
                    RuleMark(y: .value("Apport conseillé", goal))
                        .foregroundStyle(.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("\(goal.fr(0)) g").font(.caption2).foregroundStyle(.orange)
                        }
                    ForEach(days) { day in
                        PointMark(
                            x: .value("Jour", day.day, unit: .day),
                            y: .value("Protéines", day.protein)
                        )
                        .foregroundStyle(proteinColor(day.protein, goal: goal))
                        .symbolSize(period == .month ? 50 : 18)
                    }
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis {
                    if period == .month {
                        AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        }
                    } else {
                        AxisMarks(values: .stride(by: .month)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.narrow))
                        }
                    }
                }
                .chartYAxisLabel("g")
                .frame(height: 220)
                .overlay {
                    if days.isEmpty {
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
            TrendExportHeader(rubric: .protein) {
                TrendExportContent(
                    periodLabel: title, days: period == .month ? 30 : 365, chart: AnyView(card),
                    table: TrendTable(headers: ["Jour", "Protéines (g)"],
                                      rows: days.map { [TrendCSV.day($0.day), $0.protein.fr(0)] }))
            } title: {
                Text("Protéines par jour")
            }
        }
    }

    /// Même code couleur que l'onglet Journée : vert à ±10 %, orange au-delà.
    private func proteinColor(_ protein: Double, goal: Double) -> Color {
        switch ProteinStatus(protein: protein, goal: goal) {
        case .below: Theme.protein
        case .onTarget: Theme.good
        case .above: Theme.warning
        }
    }
}
