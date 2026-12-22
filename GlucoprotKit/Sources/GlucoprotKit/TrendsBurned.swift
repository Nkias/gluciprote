// Suivi : calories dépensées (sorti de TrendsView.swift).
import Charts
import SwiftUI

// MARK: - Calories dépensées

/// Calories dépensées par jour : énergie au repos et énergie active lues dans Santé (à défaut, estimées d'après le
/// profil et l'activité habituelle), avec l'apport du jour pour comparer et l'effet sur le poids.
/// Mêmes périodes et même navigation que les calories mangées.
struct BurnedTrend: View {
    @Environment(Store.self) private var store
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.scenePhase) private var scenePhase
    @State private var reader = HealthActivity()
    @State private var activeKcal: [Date: Double] = [:]
    @State private var restingKcal: [Date: Double] = [:]
    @State private var period = CaloriesTrend.Period.week
    @State private var anchor = Date.now

    /// Une part de barre : le repos, ou l'activité (lue dans Santé ou estimée).
    struct Part: Identifiable {
        let day: Date
        let kind: String
        let kcal: Double
        /// Part estimée plutôt que lue dans Santé : dessinée en plus pâle.
        let estimated: Bool
        var id: String { "\(day.timeIntervalSince1970)-\(kind)" }
    }

    struct Intake: Identifiable {
        let day: Date
        let kcal: Double
        var id: Date { day }
    }

    private static let resting = "Au repos"
    private static let activity = "Activité"
    private static let restingEstimated = "Au repos (estimé)"
    private static let activityEstimated = "Activité (estimée)"
    /// Deux tons de la même couleur : repos plus clair, activité plus foncée ; une part estimée est encore plus pâle.
    private static let restingColor = Theme.accent.opacity(0.55)
    private static let activityColor = Theme.accent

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

    /// Jours de la période, jusqu'à aujourd'hui.
    private var days: [Date] {
        var days: [Date] = []
        var day = interval.start
        let today = calendar.startOfDay(for: .now)
        while day < interval.end && day <= today {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? interval.end
        }
        return days
    }

    var body: some View {
        let settings = store.settings
        let spent = days.compactMap { day in
            WeightTrend.expenditure(day: day, settings: settings,
                                    weightKg: WeightTrend.weight(on: day, entries: store.weights, fallback: settings.weightKg),
                                    activeKcal: activeKcal[day], restingKcal: restingKcal[day])
        }
        let parts = spent.flatMap { [
            Part(day: $0.day, kind: $0.restingFromHealth ? Self.resting : Self.restingEstimated, kcal: $0.resting,
                 estimated: !$0.restingFromHealth),
            Part(day: $0.day, kind: $0.fromHealth ? Self.activity : Self.activityEstimated, kcal: $0.activity,
                 estimated: !$0.fromHealth),
        ] }
        let intakes = Dictionary(grouping: store.meals.filter { interval.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
            .map { Intake(day: $0.key, kcal: $0.value.reduce(0) { $0 + $1.kcal }) }
            .sorted { $0.day < $1.day }
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                summary(spent, intakes: intakes)
                chart(parts, intakes: intakes)
                    .frame(height: 220)
                    .overlay {
                        if settings.basalMetabolism(weightKg: settings.weightKg) == nil {
                            Text("Renseigne ta taille, ton poids, ton année de naissance et ton sexe dans Configuration")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        } else if spent.isEmpty {
                            Text("Aucun jour sur cette période")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                legend(parts)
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
            // Sans lecture de Santé, seule l'activité habituelle compte : on propose de l'activer ici.
            if !settings.readEnabled {
                Button {
                    store.settings.readEnabled = true
                    Task { await health?.requestAuthorization() }
                } label: {
                    Label("Lire mon activité dans Santé", systemImage: "figure.run")
                }
            }
        } header: {
            TrendExportHeader(rubric: .burned) {
                TrendExportContent(
                    periodLabel: title, days: period == .day ? 1 : (period == .week ? 7 : 30), chart: AnyView(card),
                    table: TrendTable(headers: ["Jour", "Repos (kcal)", "Activité (kcal)", "Mangé (kcal)"],
                                      rows: spent.map { day in
                                          [TrendCSV.day(day.day), day.resting.fr(0), day.activity.fr(0),
                                           intakes.first { $0.day == day.day }.map { $0.kcal.fr(0) } ?? ""]
                                      }))
            } title: {
                IconTitle(title: "Calories dépensées", icon: .burned)
            }
        } footer: {
            Text("Dépensé = ce que ton corps brûle au repos (même assis ou en dormant) + ton activité. Lu dans Santé (montre et téléphone) ; sans montre, la part au repos est estimée d'après ton profil. Trait rose : ce que tu as mangé. 7 700 kcal ≈ 1 kg.")
        }
        // Relue au changement de période, d'option, au retour dans l'app et quand l'autorisation vient d'être demandée.
        .task(id: ReloadKey(start: interval.start, enabled: settings.readEnabled,
                            active: scenePhase == .active, requests: health?.accessRequests ?? 0)) {
            // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
            guard UIApplication.shared.applicationState != .background else { return }
            activeKcal = settings.readEnabled ? await reader.dailyActiveKcal(in: interval) : [:]
            restingKcal = settings.readEnabled ? await reader.dailyRestingKcal(in: interval) : [:]
        }
    }

    private struct ReloadKey: Equatable {
        var start: Date
        var enabled: Bool
        var active: Bool
        var requests: Int
    }

    /// Barres empilées par jour (repos, activité), et l'apport du jour en ligne.
    private func chart(_ parts: [Part], intakes: [Intake]) -> some View {
        Chart {
            ForEach(parts) { part in
                BarMark(
                    x: .value("Jour", part.day, unit: .day),
                    y: .value("Calories", part.kcal)
                )
                .foregroundStyle(by: .value("Dépense", part.kind))
            }
            if period == .day {
                if let intake = intakes.first {
                    RuleMark(y: .value("Apport", intake.kcal))
                        .foregroundStyle(Theme.kcal)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .annotation(position: .top, alignment: .leading) {
                            Text("🍜 Mangé \(intake.kcal.fr(0)) kcal").font(.caption2).foregroundStyle(Theme.kcal)
                        }
                }
            } else {
                ForEach(intakes) { intake in
                    LineMark(
                        x: .value("Jour", intake.day, unit: .day),
                        y: .value("Apport", intake.kcal),
                        series: .value("Courbe", "apport")
                    )
                    .foregroundStyle(Theme.kcal)
                    PointMark(
                        x: .value("Jour", intake.day, unit: .day),
                        y: .value("Apport", intake.kcal)
                    )
                    .foregroundStyle(Theme.kcal)
                    .symbolSize(20)
                }
            }
        }
        .chartForegroundStyleScale(domain: [Self.resting, Self.activity, Self.restingEstimated, Self.activityEstimated],
                                   range: [Self.restingColor, Self.activityColor,
                                           Self.restingColor.opacity(0.4), Self.activityColor.opacity(0.4)])
        .chartXScale(domain: interval.start...interval.end)
        .chartXAxis {
            if period == .day {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.wide))
                }
            } else if period == .week {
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
        .chartLegend(.hidden)
    }

    /// Légende en clair : « Au repos », « Activité », et « Estimé » seulement s'il y a une part estimée.
    private func legend(_ parts: [Part]) -> some View {
        HStack(spacing: 12) {
            legendItem("Au repos", color: Self.restingColor)
            legendItem("Activité", color: Self.activityColor)
            if parts.contains(where: \.estimated) {
                legendItem("Estimé", color: Self.activityColor.opacity(0.4))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(text)
        }
    }

    /// Nombre signé au format français : « −803 », « +120 ».
    private static func signed(_ value: Double, digits: Int = 0) -> String {
        let rounded = (value * pow(10, Double(digits))).rounded() / pow(10, Double(digits)) + 0
        return "\(rounded > 0 ? "+" : "")\(rounded.fr(digits))"
    }

    @ViewBuilder
    private func summary(_ spent: [WeightTrend.Expenditure], intakes: [Intake]) -> some View {
        if !spent.isEmpty {
            let count = Double(spent.count)
            let average = spent.reduce(0) { $0 + $1.total } / count
            let resting = spent.reduce(0) { $0 + $1.resting } / count
            let activity = spent.reduce(0) { $0 + $1.activity } / count
            let eaten = intakes.isEmpty ? nil : intakes.reduce(0) { $0 + $1.kcal } / Double(intakes.count)
            let byDay = Dictionary(uniqueKeysWithValues: spent.map { ($0.day, $0.total) })
            // Écart des seuls jours avec repas : mangé moins dépensé. Sur plusieurs jours, aujourd'hui est exclu
            // (apport du matin contre la dépense d'une journée entière), comme dans la prévision.
            let balances = intakes
                .filter { period == .day || !Calendar.current.isDateInToday($0.day) }
                .compactMap { intake in byDay[intake.day].map { intake.kcal - $0 } }
            let unit = period == .day ? "kcal" : "kcal par jour"
            HStack(spacing: 8) {
                if let eaten {
                    StatTile(title: "Mangé", value: eaten.fr(0), detail: unit, foreground: Theme.kcal, background: Theme.kcalSoft,
                             icon: .eaten)
                }
                StatTile(title: "Dépensé", value: average.fr(0), detail: unit, foreground: Theme.accent, background: Theme.accentSoft,
                         icon: .burned)
                if !balances.isEmpty {
                    let balance = balances.reduce(0, +) / Double(balances.count)
                    StatTile(
                        title: "Écart",
                        value: Self.signed(balance),
                        detail: unit,
                        foreground: balance > 0 ? Theme.warning : Theme.good,
                        background: balance > 0 ? Theme.warningSoft : Theme.goodSoft
                    )
                }
            }
            let restingNote = "dont \(resting.fr(0)) au repos" + (spent.allSatisfy(\.restingFromHealth) ? "" : " (estimé)")
            let activityNote = "\(activity.fr(0)) en activité" + (spent.allSatisfy(\.fromHealth) ? "" : " (estimé)")
            Text("\(restingNote) · \(activityNote)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if !balances.isEmpty {
                let total = balances.reduce(0, +)
                let kg = Self.signed(WeightTrend.kgEquivalent(kcal: total), digits: 1)
                if period == .day {
                    let when = Calendar.current.isDateInToday(anchor) ? "Aujourd'hui" : "Ce jour-là"
                    Text("\(when) : environ \(kg) kg")
                        .font(.subheadline.bold())
                } else {
                    Text("Sur ces \(balances.count) jours : \(Self.signed(total)) kcal, soit environ \(kg) kg")
                        .font(.subheadline.bold())
                }
            }
        }
    }
}
