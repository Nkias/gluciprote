import SwiftUI

/// Écran « Doute sur le capteur » : mesures au doigt face au capteur, et périodes à exclure des statistiques.
/// Aucune consigne médicale, aucune notification, rien n'est envoyé.
struct SensorDoubtView: View {
    /// Comparaisons affichées, les plus récentes.
    private static let shown = 30

    @Environment(Store.self) private var store
    @State private var start = Date.now.addingTimeInterval(-3600)
    @State private var end = Date.now

    var body: some View {
        Form {
            AnyView(markSection)
            AnyView(periodsSection)
            AnyView(comparisonSection)
        }
        .themedList()
        .navigationTitle("Doute sur le capteur")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var markSection: some View {
        Section {
            DatePicker("Début", selection: $start, in: ...Date.now)
            DatePicker("Fin", selection: $end, in: ...Date.now)
            Button("Marquer cette période comme suspecte") {
                store.settings.suspectIntervals.append(DateInterval(start: start, end: end))
            }
            .disabled(end <= start)
        } header: {
            Text("Période suspecte")
        } footer: {
            Text("Les mesures du capteur de cette période sont exclues des statistiques et des rapports. Elles restent enregistrées. Loop, les alertes et les doses ne changent pas.")
        }
    }

    @ViewBuilder
    private var periodsSection: some View {
        let periods = store.settings.suspectIntervals.sorted { $0.start > $1.start }
        if !periods.isEmpty {
            Section("Périodes marquées") {
                ForEach(periods, id: \.self) { period in
                    HStack {
                        Text("Du \(Self.stamp(period.start)) au \(Self.stamp(period.end))")
                        Spacer()
                        Button("Retirer") { store.settings.suspectIntervals.removeAll { $0 == period } }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private var comparisonSection: some View {
        let comparisons = Array(SensorDoubt.comparisons(store.glucoseReadings).prefix(Self.shown))
        return Section {
            if comparisons.isEmpty {
                Text("Aucune mesure au doigt enregistrée.").foregroundStyle(.secondary)
            }
            ForEach(comparisons) { row($0) }
        } header: {
            Text("Doigt et capteur")
        } footer: {
            Text("La mesure du capteur retenue est la plus proche, à 10 minutes au plus. L'écart est la mesure du capteur moins la mesure au doigt.")
        }
    }

    private func row(_ comparison: SensorDoubt.Comparison) -> some View {
        let unit = store.settings.glucoseUnit
        return VStack(alignment: .leading, spacing: 4) {
            Text(Self.stamp(comparison.finger.date)).font(.subheadline.weight(.semibold))
            LabeledContent("Au doigt", value: store.settings.formatGlucose(comparison.finger.value(in: unit)))
            LabeledContent("Capteur", value: comparison.sensor.map { store.settings.formatGlucose($0.value(in: unit)) } ?? "—")
            LabeledContent("Écart", value: Self.differenceText(comparison, unit: unit))
            LabeledContent("Délai entre les deux", value: comparison.delay.map { "\((abs($0) / 60).fr(0)) min" } ?? "—")
        }
        .font(.callout)
    }

    private static func differenceText(_ comparison: SensorDoubt.Comparison, unit: GlucoseUnit) -> String {
        guard let difference = comparison.difference else { return "—" }
        let sign = difference > 0 ? "+" : difference < 0 ? "−" : ""
        let value = "\(sign)\(abs(difference * unit.fromMgdl).fr(unit.fractionDigits)) \(unit.label)"
        return comparison.percent.map { "\(value) (\(sign)\(abs($0).fr(0)) %)" } ?? value
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: "fr_FR")))
    }
}
