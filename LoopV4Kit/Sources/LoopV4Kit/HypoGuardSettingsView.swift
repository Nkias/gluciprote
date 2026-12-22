import SwiftUI

/// Réglages de la garde anti-hypo de Loop et du seuil de prévision basse (V103), ouverts depuis la page Alertes.
/// Chaque changement est enregistré tout de suite et lu à la boucle suivante.
public struct HypoGuardSettingsView: View {
    private let store: HypoGuardSettingsStore
    @State private var settings: HypoGuardSettings
    @State private var lowPrediction: Double
    @State private var confirmingReset = false

    public init(store: HypoGuardSettingsStore = HypoGuardSettingsStore()) {
        self.store = store
        _settings = State(initialValue: store.settings)
        _lowPrediction = State(initialValue: store.lowPredictionLimit)
    }

    public var body: some View {
        Form {
            urgentSection
            fastSection
            slowSection
            predictionSection
            Section {
                Button("Remettre les valeurs d'origine") { confirmingReset = true }
            } footer: {
                Text("Sous \(Int(HypoGuardSettings.floor)) mg/dL, l'alarme sonne et la basale est coupée, quels que soient ces réglages.")
            }
        }
        .navigationTitle("Garde anti-hypo")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: settings) { _, new in store.settings = new }
        .onChange(of: lowPrediction) { _, new in store.lowPredictionLimit = new }
        .confirmationDialog("Remettre les valeurs d'origine ?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Remettre") {
                settings = HypoGuardSettings()
                lowPrediction = HypoGuardSettingsStore.lowPredictionStandard
            }
            Button("Annuler", role: .cancel) {}
        }
    }

    private var urgentSection: some View {
        Section {
            Toggle("Active", isOn: $settings.urgentEnabled)
            if settings.urgentEnabled {
                row("Glycémie sous", $settings.urgentLow, HypoGuardSettings.urgentLowRange, step: 1, unit: "mg/dL")
            }
            minutes("Coupure de basale", $settings.longCutMinutes, HypoGuardSettings.longCutRange)
        } header: {
            Text("Hypoglycémie")
        } footer: {
            Text("Sonne toujours. La durée de coupure vaut aussi pour la chute brutale.")
        }
    }

    private var fastSection: some View {
        Section {
            Toggle("Active", isOn: $settings.fastEnabled)
            if settings.fastEnabled {
                row("Glycémie sous", $settings.fastCeiling, HypoGuardSettings.fastCeilingRange, step: 5, unit: "mg/dL")
                row("Chute d'au moins", $settings.fastRate, HypoGuardSettings.fastRateRange, step: 0.5, unit: "mg/dL par min")
                sound($settings.fastSound)
            }
        } header: {
            Text("Chute brutale")
        }
    }

    private var slowSection: some View {
        Section {
            Toggle("Active", isOn: $settings.slowEnabled)
            if settings.slowEnabled {
                row("Glycémie à ou sous", $settings.slowCeiling, HypoGuardSettings.slowCeilingRange, step: 5, unit: "mg/dL")
                row("Perte en 15 min", $settings.slowDrop, HypoGuardSettings.slowDropRange, step: 1, unit: "mg/dL")
                minutes("Coupure de basale", $settings.shortCutMinutes, HypoGuardSettings.shortCutRange)
                sound($settings.slowSound)
                Toggle("Sans son après un repas", isOn: $settings.quietAfterMeal)
                if settings.quietAfterMeal {
                    row("Pendant", $settings.quietAfterMealHours, HypoGuardSettings.quietHoursRange, step: 0.5, unit: "h")
                }
            }
        } header: {
            Text("Baisse progressive")
        } footer: {
            Text("Si la glycémie vient de se stabiliser (deux mesures égales), elle reste sans son. Après un repas avec bolus aussi, tant que Loop ne prévoit pas de passer sous 70 mg/dL. La basale est coupée dans les deux cas. Une alarme sans son reste affichée et inscrite au journal. Sous 70 mg/dL, elle sonne toujours.")
        }
    }

    private var predictionSection: some View {
        Section {
            row("Prévision sous", $lowPrediction, HypoGuardSettingsStore.lowPredictionRange, step: 5, unit: "mg/dL")
        } header: {
            Text("Doses automatiques bloquées")
        } footer: {
            Text("Si la prévision passe sous ce seuil, aucune dose automatique ne part. Plus le seuil est bas, plus Loop peut envoyer d'insuline. Valeur d'origine : \(Int(HypoGuardSettingsStore.lowPredictionStandard)) mg/dL.")
        }
    }

    private func row(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        Stepper(value: value, in: range, step: step) {
            LabeledContent(title, value: "\(LoopActions.number(value.wrappedValue, digits: 1)) \(unit)")
        }
    }

    private func minutes(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        Stepper(value: value, in: range, step: 15) { LabeledContent(title, value: "\(value.wrappedValue) min") }
    }

    private func sound(_ value: Binding<GuardSoundChoice>) -> some View {
        Picker("Son", selection: value) {
            ForEach(GuardSoundChoice.allCases) { Text($0.label).tag($0) }
        }
    }
}
