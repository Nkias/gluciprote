// Dashboard de Gluciprote seule (suivi du diabète coupé) : alimentation, équilibre et perte de poids.
// Les sections de nutriments, d'assiette, de temps dans la cible et d'activité sont dans `DashboardFoodDetails`.
import SwiftUI

struct DashboardFoodSections: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let period: DashboardPeriod
    let now: Date
    /// Gardés par `DashboardView`, qui attache la feuille de saisie du poids à sa liste.
    @Binding var weightActiveKcal: [Date: Double]
    @Binding var enteringWeight: Bool

    private static let dash = "—"
    private static let freshReading: TimeInterval = 20 * 60

    private var settings: Settings { store.settings }
    private var unit: GlucoseUnit { settings.glucoseUnit }
    private var needs: EnergyNeeds? { settings.energyNeeds(now: now) }
    private var calorieGoal: Double? { NutritionGoals.calorieGoal(settings, now: now) }
    private var eaten: Double? { DashboardFoodFacts.eatenToday(meals: store.meals, now: now, calendar: .current) }
    private var left: Double? {
        DashboardFoodFacts.caloriesLeft(goal: calorieGoal, meals: store.meals, now: now, calendar: .current)
    }
    private var sensor: [GlucoseReading] {
        store.glucoseReadings.filter { $0.source.isSensor && $0.date <= now }.sorted { $0.date < $1.date }
    }
    /// Mesure du capteur de moins de 20 min : la glycémie actuelle.
    private var latest: GlucoseReading? {
        sensor.last.flatMap { now.timeIntervalSince($0.date) <= Self.freshReading ? $0 : nil }
    }

    var body: some View {
        nowSection
        if latest != nil { forecastSection }
        caloriesSection
        WeightTrendCard(activeKcal: $weightActiveKcal, entering: $enteringWeight)
        weightTargetSection
        DashboardFoodDetails(period: period, now: now)
        DashboardGoalsSection(period: period, now: now, loopActive: false)
    }

    // MARK: En ce moment

    private var nowSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                Text(latest.map { $0.value(in: unit).fr(unit.fractionDigits) } ?? Self.dash)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                Text(unit.label).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(left.map { "\($0.fr(0)) kcal" } ?? Self.dash).font(.title2.bold())
                    Text("calories restantes").font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("En ce moment")
        }
    }

    // MARK: Graphe 3 h + 3 h

    private var forecastSection: some View {
        Section {
            if let points = forecastPoints, !points.isEmpty {
                ForecastChart(points: points, past: ForecastWindow.pastPoints(store.glucoseReadings, now: now, unit: unit),
                              settings: settings)
                    .frame(height: 230)
            } else {
                Text("—").font(.title2).foregroundStyle(.secondary)
            }
        } header: {
            Text("Prévision · 3 h passées + 3 h")
        }
    }

    private var forecastPoints: [GlucoseForecast.Point]? {
        PilotForecastSection.curve(loop: loop, readings: store.glucoseReadings, meals: store.meals,
                                   settings: settings, now: now).points.map { ForecastPilot.cut($0) }
    }

    // MARK: Poids cible

    private var weightTargetSection: some View {
        Section {
            LabeledContent("Poids cible", value: settings.targetWeightKg > 0 ? "\(settings.targetWeightKg.fr(1)) kg" : Self.dash)
            LabeledContent("Date estimée", value: needs?.estimatedDate.map { $0.formatted(.dateTime.day().month(.wide).year()) } ?? Self.dash)
        } header: {
            Text("Objectif de poids")
        }
    }

    // MARK: Calories

    private var caloriesSection: some View {
        Section {
            LabeledContent("Calories mangées", value: eaten.map { "\($0.fr(0)) kcal" } ?? Self.dash)
            LabeledContent("Objectif", value: calorieGoal.map { "\($0.fr(0)) kcal" } ?? Self.dash)
            LabeledContent("Déficit du jour", value: deficitText)
        } header: {
            Text("Calories du jour")
        } footer: {
            Text("Déficit : besoins pour garder ton poids moins les calories mangées. « — » si un aliment n'a pas de calories connues.")
        }
    }

    private var deficitText: String {
        guard let needs, let eaten else { return Self.dash }
        return "\((needs.maintenance - eaten).fr(0)) kcal"
    }
}
