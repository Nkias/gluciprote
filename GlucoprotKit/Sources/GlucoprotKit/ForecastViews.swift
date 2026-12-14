import Charts
import SwiftUI

/// Écran Repas › Prévision des 3 prochaines heures, d'après le capteur, les repas et les bolus.
struct ForecastSection: View {
    @Environment(Store.self) private var store
    let forecast: GlucoseForecast
    /// Écran Repas : ligne « Fiabilité récente », qui ouvre Analyse › Fiabilité des prévisions.
    var showsReliability = false

    var body: some View {
        let settings = store.settings
        let low = forecast.minimum
        let high = forecast.maximum
        Section {
            HStack(spacing: 8) {
                StatTile(title: "Plus bas", value: low.value.fr(settings.glucoseUnit.fractionDigits),
                         detail: "vers \(low.date.formatted(date: .omitted, time: .shortened))",
                         foreground: low.value < settings.rangeLow ? Theme.danger : Theme.neutral,
                         background: low.value < settings.rangeLow ? Theme.dangerSoft : Theme.neutralSoft)
                StatTile(title: "Plus haut", value: high.value.fr(settings.glucoseUnit.fractionDigits),
                         detail: "vers \(high.date.formatted(date: .omitted, time: .shortened))",
                         foreground: high.value > settings.rangeHigh ? Theme.warning : Theme.neutral,
                         background: high.value > settings.rangeHigh ? Theme.warningSoft : Theme.neutralSoft)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))

            ForecastChart(points: forecast.points, past: ForecastWindow.pastPoints(store.glucoseReadings, now: forecast.start, unit: settings.glucoseUnit), settings: settings)
                .frame(height: 150)

            ForEach(forecast.alerts) { alert in
                AlertRow(alert: alert)
            }

            if let caveat = forecast.caveat {
                Label(caveat, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if showsReliability, let error = ForecastStats.recentReliability(store.forecastJournal, now: .now) {
                NavigationLink {
                    ForecastReliabilityView()
                } label: {
                    Label("Fiabilité récente : ± \(ForecastFormat.glucose(error, settings: settings)) à 2 h", systemImage: "scope")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Prévision sur 3 h")
        } footer: {
            Text("Estimation sans IA (\(forecast.algorithm.label)), à partir de la dernière mesure du capteur (\(forecast.start.formatted(date: .omitted, time: .shortened))), \(forecast.algorithm == .custom ? "des glucides et des bolus saisis, avec les réglages appris sur les données de l'un des auteurs de l'app.\nUn resucrage non saisi n'est pas vu" : "de sa tendance, des glucides que le capteur n'a pas encore vus et de l'insuline active").\nLa basale est supposée équilibrée.\nCourbes de Loop et de Trio, et comparaison : Autre › Prévision.\nIndicatif : la mesure du capteur fait foi.")
        }
    }
}

extension TrioForecast.CurveKind {
    /// Couleurs proches de celles de Trio : insuline bleue, glucides orange, hausse vue jaune, basale coupée cyan.
    var color: Color {
        switch self {
        case .iob: Color(UIColor(hex: 0x3B82F6))
        case .cob: Theme.carbs
        case .uam: Color(UIColor(hex: 0xC9A100))
        case .zt: Color(UIColor(hex: 0x0EA5B7))
        }
    }
}

struct ForecastLegend: View {
    let curves: [TrioForecast.Curve]

    var body: some View {
        HStack(spacing: 10) {
            item("Trio", color: Theme.accent, width: 2.5)
            ForEach(curves) { curve in
                item(curve.kind.label, color: curve.kind.color.opacity(0.75), width: 1.2)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func item(_ text: String, color: Color, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 12, height: width)
            Text(text)
        }
    }
}

struct ForecastChart: View {
    let points: [GlucoseForecast.Point]
    /// Mesures du capteur des 3 h passées, tracées en trait plein avant la prévision.
    var past: [GlucoseForecast.Point] = []
    /// Courbes d'oref (Autre › Prévision), fines et pâles ; vide pour la prévision principale.
    var curves: [TrioForecast.Curve] = []
    /// Nom de la courbe principale.
    var mainLabel = "Prévision"
    let settings: Settings

    var body: some View {
        Chart {
            RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.1))
            RuleMark(y: .value("Hypo", settings.glucoseUnit.hypoThreshold))
                .foregroundStyle(Theme.danger.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            ForEach(curves) { curve in
                ForEach(curve.points) { point in
                    LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                             series: .value("Courbe", curve.kind.label))
                        .foregroundStyle(curve.kind.color.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                        .interpolationMethod(.catmullRom)
                }
            }
            ForEach(past) { point in
                LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                         series: .value("Courbe", "Capteur"))
                    .foregroundStyle(Theme.neutral)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(points) { point in
                LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value),
                         series: .value("Courbe", mainLabel))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                    .interpolationMethod(.catmullRom)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
    }
}

/// Carte Bolus › moment idéal pour manger, effet attendu et durée couverte.
struct BolusTimingView: View {
    let timing: BolusTiming
    let settings: Settings
    let hero: Bool

    var body: some View {
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let covered = timing.coverageEnd.timeIntervalSince(timing.eatAt) / 60
        let rise = timing.peak.value - timing.atMeal
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(timing.delayMinutes > 0
                     ? "Si tu fais ton bolus maintenant, mange dans \(timing.delayMinutes) min (vers \(time(timing.eatAt)))."
                     : "Si tu fais ton bolus maintenant, mange tout de suite.")
                    .font(.subheadline.bold())
            } icon: {
                Image(systemName: "clock")
            }
            if let note = timing.note {
                Text(note).font(.caption)
            }
            Text(rise >= 10 * settings.glucoseUnit.fromMgdl
                 ? "Effet attendu : pic vers \(settings.formatGlucose(timing.peak.value)) à \(time(timing.peak.date)), puis vers \(settings.formatGlucose(timing.atEnd)) à \(time(timing.coverageEnd))."
                 : "Effet attendu : pas de pic marqué, vers \(settings.formatGlucose(timing.atEnd)) à \(time(timing.coverageEnd)).")
                .font(.caption)
            Text("Ce bolus couvre le repas environ \(Self.duration(covered)), jusqu'à \(time(timing.coverageEnd)). Contrôle automatique vers \(time(timing.checkAt)).")
                .font(.caption)
        }
        .foregroundStyle(hero ? Theme.heroMuted : Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    /// « 3 h 30 », « 45 min ».
    static func duration(_ minutes: Double) -> String {
        let rounded = Int((minutes / 15).rounded() * 15)
        guard rounded >= 60 else { return "\(rounded) min" }
        return rounded % 60 == 0 ? "\(rounded / 60) h" : "\(rounded / 60) h \(rounded % 60)"
    }
}

/// Journée › Analyse détaillée d'un repas.
struct MealAnalysisView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let meal: Meal

    var body: some View {
        let settings = store.settings
        let digits = settings.glucoseUnit.fractionDigits
        NavigationStack {
            List {
                if let analysis = MealAnalysis.make(for: store.insulinMeal(meal), meals: store.insulinMeals, readings: store.glucoseReadings, settings: settings) {
                    Section {
                        HStack(spacing: 8) {
                            StatTile(title: "Départ", value: analysis.startValue.fr(digits),
                                     detail: analysis.start.formatted(date: .omitted, time: .shortened),
                                     foreground: Theme.neutral, background: Theme.neutralSoft)
                            if let peak = analysis.peak {
                                StatTile(title: "Pic", value: peak.value.fr(digits),
                                         detail: peak.date.formatted(date: .omitted, time: .shortened),
                                         foreground: peak.value > settings.rangeHigh ? Theme.warning : Theme.good,
                                         background: peak.value > settings.rangeHigh ? Theme.warningSoft : Theme.goodSoft)
                            }
                            if let low = analysis.low {
                                StatTile(title: "Plus bas", value: low.value.fr(digits),
                                         detail: low.date.formatted(date: .omitted, time: .shortened),
                                         foreground: low.value < settings.rangeLow ? Theme.danger : Theme.neutral,
                                         background: low.value < settings.rangeLow ? Theme.dangerSoft : Theme.neutralSoft)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                    }

                    Section {
                        AnalysisChart(analysis: analysis, settings: settings)
                            .frame(height: 220)
                    } header: {
                        Text("Réel et attendu")
                    } footer: {
                        Text("Trait plein : capteur. Pointillés : courbe attendue avec les glucides et les bolus enregistrés, sans IA.")
                    }

                    Section("Repas et doses") {
                        ForEach(analysis.rows) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(row.meal.date.formatted(date: .omitted, time: .shortened)).font(.headline)
                                    Text(row.meal.resolvedMoment.label).foregroundStyle(.secondary)
                                    Spacer()
                                    if let g = row.glucose {
                                        Text(settings.formatGlucose(g)).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Pill(text: "\(row.meal.carbs.fr()) g gluc.", foreground: Theme.carbs, background: Theme.carbsSoft)
                                    Pill(text: "fait \(row.meal.bolus.fr(1)) U", foreground: Theme.accent, background: Theme.accentSoft)
                                    let gap = row.advised - row.meal.bolus
                                    Pill(text: "calcul \(row.advised.fr(1)) U",
                                         foreground: abs(gap) >= 1 ? Theme.warning : Theme.neutral,
                                         background: abs(gap) >= 1 ? Theme.warningSoft : Theme.neutralSoft)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Section {
                        if analysis.causes.isEmpty {
                            Label("La courbe suit ce qui était attendu : rien d'anormal.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Theme.good)
                        }
                        ForEach(analysis.causes) { cause in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: cause.symbol)
                                    .font(.headline)
                                    .foregroundStyle(cause.impact == .infinity ? Theme.good : cause.impact >= 0 ? Theme.warning : Theme.danger)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(cause.title).font(.headline)
                                    Text(cause.text)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } header: {
                        Text("Pourquoi cette courbe ?")
                    } footer: {
                        Text("Calcul indicatif, avec ton ratio (\(settings.carbRatioText(at: meal.date))), ta sensibilité (\(settings.sensitivity.fr(digits))) et une insuline active sur \(Settings.hoursText(settings.insulinDurationHours)). À discuter avec ton équipe médicale avant de changer un réglage.")
                    }

                    CoachSection(analysis: analysis)

                    if meal.date > .now.addingTimeInterval(-5 * 3600),
                       let forecast = GlucoseForecast.make(readings: store.glucoseReadings, meals: store.insulinMeals, settings: settings) {
                        ForecastSection(forecast: forecast)
                    }
                } else {
                    ContentUnavailableView(
                        "Analyse impossible",
                        systemImage: "chart.line.downtrend.xyaxis",
                        description: Text("Il faut une glycémie au moment du repas : une mesure du capteur, ou une glycémie saisie avec le repas.")
                    )
                }
            }
            .themedList()
            .navigationTitle("Analyse du repas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }
}

private struct AnalysisChart: View {
    let analysis: MealAnalysis
    let settings: Settings

    var body: some View {
        Chart {
            RectangleMark(yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
                .foregroundStyle(Theme.good.opacity(0.1))
            ForEach(analysis.expected) { point in
                LineMark(x: .value("Heure", point.date), y: .value("Attendu", point.value), series: .value("Courbe", "Attendu"))
                    .foregroundStyle(Theme.muted)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
            ForEach(analysis.real) { point in
                LineMark(x: .value("Heure", point.date), y: .value("Capteur", point.value), series: .value("Courbe", "Capteur"))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    .interpolationMethod(.catmullRom)
            }
            ForEach(analysis.rows) { row in
                RuleMark(x: .value("Repas", row.meal.date))
                    .foregroundStyle(Theme.carbs.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("\(row.meal.carbs.fr()) g · \(row.meal.bolus.fr(1)) U")
                            .font(.caption2)
                            .foregroundStyle(Theme.carbs)
                    }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            }
        }
    }
}
