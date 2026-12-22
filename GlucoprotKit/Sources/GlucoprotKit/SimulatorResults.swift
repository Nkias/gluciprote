import Charts
import SwiftUI

/// Résultats du simulateur : effets, pic, point bas, valeur à 4 h, alerte et courbe.
struct SimulatorResults: View {
    let output: MealSimulation.Output
    let settings: Settings
    /// Sensibilité et cible lues dans Loop pour l'heure choisie.
    let fromLoop: Bool

    private var threshold: Double { MealSimulation.lowAlertMgdl * settings.glucoseUnit.fromMgdl }

    var body: some View {
        if let low = output.firstLow {
            Section {
                Label("La courbe passe sous \(settings.formatGlucose(threshold)) à \(low.date.hourMinuteText).",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(Theme.danger)
            }
        }
        Section {
            LabeledContent("Hausse due aux glucides", value: output.carbRise.map { "+\(settings.formatGlucose($0))" } ?? "—")
            LabeledContent("Baisse due à l'insuline", value: output.insulinFall.map { "−\(settings.formatGlucose($0))" } ?? "—")
            LabeledContent("Pic", value: text(output.peak))
            LabeledContent("Point le plus bas", value: text(output.lowest))
            LabeledContent("Valeur à 4 h", value: output.final.map { settings.formatGlucose($0.value) } ?? "—")
        } header: {
            Text("Effets")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if output.points.isEmpty {
                    Text("Courbe indisponible : il manque la glycémie, la dose, l'insuline active ou un réglage.")
                }
                if !output.points.isEmpty && output.insulinLeft >= 0.05 {
                    Text("Au bout de 4 h, \(output.insulinLeft.fr(2)) U agissent encore : la glycémie peut encore baisser.")
                }
                Text("Basale supposée équilibrée, tendance du capteur ignorée.")
                Text("Sensibilité : \(settings.formatGlucose(settings.sensitivity)) par U. Cible : \(settings.formatGlucose(settings.targetGlucose)). "
                     + (fromLoop ? "Réglages de Loop à l'heure choisie." : "Réglages Gluciprote."))
            }
        }
        if !output.points.isEmpty {
            Section("Courbe sur 4 h") {
                Chart {
                    ForEach(output.points) { point in
                        LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value))
                            .foregroundStyle(Theme.accent)
                    }
                    RuleMark(y: .value("Seuil", threshold))
                        .lineStyle(StrokeStyle(dash: [4]))
                        .foregroundStyle(Theme.danger)
                }
                .frame(height: 180)
            }
        }
    }

    private func text(_ point: MealSimulation.Point?) -> String {
        point.map { "\(settings.formatGlucose($0.value)) à \($0.date.hourMinuteText)" } ?? "—"
    }
}
