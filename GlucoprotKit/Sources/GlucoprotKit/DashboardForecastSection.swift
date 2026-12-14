// Graphes de prévision du Dashboard : graphe 1 (algorithme qui pilote Loop, cône d'incertitude, bolus) puis
// graphe 2 (prochain repas). Chacun montre 3 h passées et 3 h de prévision. Affichage seulement.
import Charts
import SwiftUI

struct DashboardForecastSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let live: DashboardLive

    private var settings: Settings { store.settings }
    private var unit: GlucoseUnit { settings.glucoseUnit }

    /// Prévision de l'algorithme qui pilote, coupée à 3 h ; nil sans mesure récente du capteur.
    private var points: [GlucoseForecast.Point]? {
        PilotForecastSection.curve(loop: loop, readings: store.glucoseReadings, meals: store.meals,
                                   settings: settings, now: live.now).points.map { ForecastPilot.cut($0) }
    }

    private var pilotLabel: String { ForecastPilot(id: loop?.pumpPilotAlgorithmID).label }

    private var bands: [ForecastCone.Band]? {
        points.flatMap { ForecastCone.bands(points: $0, errors: ForecastCone.errors(store.forecastJournal), unit: unit) }
    }

    var body: some View {
        Section {
            if let points, !points.isEmpty {
                PilotChart(points: points, bands: bands, past: ForecastWindow.pastPoints(store.glucoseReadings, now: live.now, unit: unit),
                           boluses: boluses, settings: settings, now: live.now)
                    .frame(height: 230)
                sentence(points)
            } else {
                Text("—").font(.title2).foregroundStyle(.secondary)
                Text("Pas de prévision : il faut une mesure du capteur de moins de 20 min.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Prévision · \(pilotLabel) · 3 h passées + 3 h")
        } footer: {
            Text("La fourchette vient de l'écart moyen mesuré entre tes prévisions passées et le capteur, à chaque horizon (au moins \(ForecastStats.recentMinimum) prévisions mesurées). Sans assez de mesures, il n'y a ni cône ni fourchette.")
        }
        DashboardNextMealSection(live: live)
    }

    @ViewBuilder
    private func sentence(_ points: [GlucoseForecast.Point]) -> some View {
        if let text = ForecastCone.sentence(points: points, bands: bands, now: live.now, unit: unit) {
            Text(text).font(.subheadline.weight(.semibold))
        } else {
            Text("Dans \(ForecastWindow.futureHours) h : —").font(.subheadline.weight(.semibold))
        }
    }

    /// Bolus des 3 h passées, marqués sur la courbe.
    private var boluses: [InsulinDelivery] {
        let start = live.now.addingTimeInterval(-Double(ForecastWindow.pastHours) * 3600)
        return live.recentDeliveries.filter { $0.kind == .bolus && $0.units > 0 && $0.start >= start && $0.start <= live.now }
    }
}

/// Courbe du graphe 1 : plage cible, capteur, cône, prévision pointillée, bolus.
struct PilotChart: View {
    let points: [GlucoseForecast.Point]
    let bands: [ForecastCone.Band]?
    let past: [GlucoseForecast.Point]
    let boluses: [InsulinDelivery]
    let settings: Settings
    let now: Date

    var body: some View {
        Chart {
            RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.1))
            RuleMark(y: .value("Hypo", settings.glucoseUnit.hypoThreshold))
                .foregroundStyle(Theme.danger.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            RuleMark(x: .value("Maintenant", now))
                .foregroundStyle(Color.secondary.opacity(0.5))
                .annotation(position: .top, alignment: .leading) { Text("maintenant").font(.caption2).foregroundStyle(.secondary) }
            cone
            sensorLine
            forecastLine
            ForEach(boluses) { bolus in
                if let value = nearest(bolus.start) {
                    PointMark(x: .value("Heure", bolus.start), y: .value("Glycémie", value))
                        .symbol(.diamond).symbolSize(70).foregroundStyle(Theme.protein)
                        .annotation(position: .bottom) { Text("\(bolus.units.fr(1)) U").font(.caption2).foregroundStyle(Theme.protein) }
                }
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-Double(ForecastWindow.pastHours) * 3600)...now.addingTimeInterval(Double(ForecastWindow.futureHours) * 3600))
        .chartYScale(domain: .automatic(includesZero: false))
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
    }

    @ChartContentBuilder
    private var cone: some ChartContent {
        ForEach(bands ?? []) { band in
            AreaMark(x: .value("Heure", band.date), yStart: .value("Bas", band.low), yEnd: .value("Haut", band.high),
                     series: .value("Courbe", "Cône"))
                .foregroundStyle(Theme.accent.opacity(0.15))
        }
    }

    @ChartContentBuilder
    private var sensorLine: some ChartContent {
        ForEach(past) { point in
            LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value), series: .value("Courbe", "Capteur"))
                .foregroundStyle(Theme.neutral)
                .lineStyle(StrokeStyle(lineWidth: 2))
        }
    }

    @ChartContentBuilder
    private var forecastLine: some ChartContent {
        ForEach(points) { point in
            LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value), series: .value("Courbe", "Prévision"))
                .foregroundStyle(Theme.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                .interpolationMethod(.catmullRom)
        }
    }

    /// Valeur du capteur la plus proche de l'heure du bolus (pour poser le marqueur sur la courbe).
    private func nearest(_ date: Date) -> Double? {
        past.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.value
    }
}
