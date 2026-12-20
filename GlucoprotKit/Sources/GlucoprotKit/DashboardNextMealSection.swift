// Graphe 2 du Dashboard : prévision au prochain repas. 3 h passées, maintenant, coupure « ≈ » jusqu'au repas, puis
// les 3 h qui suivent le repas avec la dose habituelle et sans dose. Affichage seulement : aucune dose n'est envoyée.
import Charts
import SwiftUI

struct DashboardNextMealSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let live: DashboardLive
    @State private var chosenID: String?

    private var settings: Settings { store.settings }

    private var choices: [NextMealChoice] {
        NextMealForecast.choices(habits: loop?.preBolusHabits(now: live.now) ?? [], expected: loop?.expectedMeals(now: live.now) ?? [],
                                 meals: store.meals, settings: settings, now: live.now)
    }

    private var forecast: NextMealForecast? {
        let all = choices
        guard let meal = all.first(where: { $0.id == chosenID }) ?? all.first else { return nil }
        let curve = PilotForecastSection.curve(loop: loop, readings: store.glucoseReadings, meals: store.meals,
                                               settings: settings, now: live.now).points ?? []
        return NextMealForecast.make(meal: meal, forecast: curve, settings: settings)
    }

    /// Repas passé ou en cours, écrit en haut du graphe.
    private var pastMoment: MealMoment? {
        NextMealForecast.pastMeal(habits: loop?.preBolusHabits(now: live.now) ?? [], meals: store.meals, settings: settings, now: live.now)
    }

    var body: some View {
        Section {
            if let forecast {
                picker(forecast.meal)
                MealForecastChart(forecast: forecast, past: ForecastWindow.pastPoints(store.glucoseReadings, now: live.now, unit: settings.glucoseUnit),
                                  settings: settings, now: live.now, pastMoment: pastMoment)
                    .frame(height: 230)
                Text(forecast.sentence).font(.footnote).foregroundStyle(.secondary)
                if forecast.curves == nil {
                    Text("Courbes : — (glucides ou dose habituelle inconnus pour ce repas).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("—").font(.title2).foregroundStyle(.secondary)
            }
        } header: {
            Text("Prévision au prochain repas")
        }
    }

    private func picker(_ selected: NextMealChoice) -> some View {
        Picker("Repas", selection: Binding(get: { selected.id }, set: { chosenID = $0 })) {
            ForEach(choices) { Text($0.moment.label).tag($0.id) }
        }
        .pickerStyle(.menu)
    }
}

/// Position horizontale du graphe 2 : le passé et maintenant à l'échelle réelle, l'intervalle jusqu'au repas
/// ramené à une largeur fixe (la coupure « ≈ »), puis les 3 h du repas à l'échelle réelle.
struct MealChartAxis {
    let now: Date
    let mealTime: Date
    /// Largeur visuelle de la coupure, en secondes d'échelle.
    static let gap: TimeInterval = 30 * 60

    /// Position en secondes d'échelle ; nil pour une date dans la coupure.
    func position(_ date: Date) -> Double? {
        if date <= now { return date.timeIntervalSince(now) }
        if date >= mealTime { return Self.gap + date.timeIntervalSince(mealTime) }
        return nil
    }

    var domain: ClosedRange<Double> {
        -Double(ForecastWindow.pastHours) * 3600...(Self.gap + Double(ForecastWindow.futureHours) * 3600)
    }
}

struct MealForecastChart: View {
    let forecast: NextMealForecast
    let past: [GlucoseForecast.Point]
    let settings: Settings
    let now: Date
    /// Repas passé ou en cours, écrit en haut du graphe ; nil : rien.
    var pastMoment: MealMoment?

    private var axis: MealChartAxis { MealChartAxis(now: now, mealTime: forecast.meal.time) }

    var body: some View {
        Chart {
            RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.1))
            RuleMark(x: .value("Maintenant", 0))
                .foregroundStyle(Color.secondary.opacity(0.5))
            mealRule
            line(past, name: "Capteur", dash: [])
            if let curves = forecast.curves {
                line(curves.withDose, name: "Avec la dose habituelle", dash: [])
                line(curves.withoutDose, name: "Sans dose", dash: [6, 4])
            }
        }
        .chartXScale(domain: axis.domain)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis(.hidden)
        .chartForegroundStyleScale(["Capteur": Theme.neutral, "Avec la dose habituelle": Theme.accent, "Sans dose": Theme.warning])
        .chartLegend(position: .bottom)
        .overlay(alignment: .topLeading) { pastLabel }
    }

    /// Repas passé ou en cours, en haut à gauche, en blanc (couleur primaire : blanche en mode sombre).
    @ViewBuilder
    private var pastLabel: some View {
        if let pastMoment {
            Text(pastMoment.label).font(.caption2.bold()).foregroundStyle(Color.primary)
        }
    }

    /// Un seul trait vertical avec son étiquette en bas du graphe : celui du repas à venir sélectionné.
    @ChartContentBuilder
    private var mealRule: some ChartContent {
        RuleMark(x: .value("Repas", MealChartAxis.gap))
            .foregroundStyle(Theme.carbs.opacity(0.6))
            .annotation(position: .bottom, alignment: .center, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                Text(forecast.meal.moment.label).font(.caption2).foregroundStyle(Theme.carbs)
            }
    }

    @ChartContentBuilder
    private func line(_ points: [GlucoseForecast.Point], name: String, dash: [CGFloat]) -> some ChartContent {
        ForEach(points) { point in
            if let x = axis.position(point.date) {
                LineMark(x: .value("Position", x), y: .value("Glycémie", point.value), series: .value("Courbe", name))
                    .foregroundStyle(by: .value("Courbe", name))
                    .lineStyle(StrokeStyle(lineWidth: 2.2, dash: dash))
            }
        }
    }
}
