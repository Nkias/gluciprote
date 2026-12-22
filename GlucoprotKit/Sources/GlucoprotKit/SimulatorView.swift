import SwiftUI

/// Écran « Simuler » : saisies et insuline active. Simulation seulement, aucun bouton d'envoi ni d'enregistrement.
struct SimulatorView: View {
    /// Glucides préremplis et resucrage, repris de l'écran Repas.
    var initialCarbs: Double = 0
    var resugar = false

    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @Environment(\.loopBridge) private var loop

    @State private var now = Date.now
    @State private var pickedTime = Date.now
    @State private var glucose: Double?
    @State private var glucoseFromSensor = false
    @State private var carbs: Double?
    /// nil : la dose calculée par l'écran Repas.
    @State private var units: Double?
    @State private var leadMinutes = 0
    @State private var insulinAfterMeal = false
    @State private var startsFromZero = false
    @State private var reading: ActiveInsulinReading?
    @State private var loaded = false
    @FocusState private var keyboardFocused: Bool

    private var start: Date { MealSimulation.resolvedStart(pickedTime, now: now) }

    private var hourTherapy: LoopHourTherapy? { loop?.hourTherapy(at: start) }

    private var settings: Settings { MealSimulation.settings(store.settings, hour: hourTherapy) }

    /// Insuline active à l'heure de départ, nil tant qu'elle est inconnue.
    private var activeAtStart: Double? {
        reading.map {
            MealSimulation.activeInsulin(at: start, now: now, known: $0.value, meals: store.insulinMeals, settings: settings)
        }
    }

    private var dose: BolusResult? {
        // Comme l'écran Repas : avec une pompe, sans valeur de Loop, aucune dose.
        let known = reading?.forDose(usesPump: loop?.isPumpConfigured == true) != nil
        return MealSimulation.mealScreenDose(carbs: carbs ?? 0, glucose: glucose, resugar: resugar, insulinOnBoard: known ? activeAtStart : nil,
                                      meals: store.insulinMeals, settings: settings, at: start)
    }

    private var output: MealSimulation.Output {
        MealSimulation.run(.init(now: now, start: start, glucose: glucose, carbs: carbs ?? 0, units: units ?? dose?.total,
                                 insulinLeadMinutes: insulinAfterMeal ? -leadMinutes : leadMinutes,
                                 startsFromZero: startsFromZero, activeInsulin: reading?.value, meals: store.insulinMeals),
                           settings: settings)
    }

    var body: some View {
        let output = output
        Form {
            Section {
                Label("Simulation, ne remplace pas le calcul du repas", systemImage: "info.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            AnyView(startSection)
            AnyView(mealSection)
            AnyView(activeSection(output))
            AnyView(SimulatorResults(output: output, settings: settings,
                                     fromLoop: (hourTherapy?.sensitivity ?? 0) > 0 && (hourTherapy?.target ?? 0) > 0))
        }
        .themedList()
        .navigationTitle("Simuler")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("OK") { keyboardFocused = false }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard !loaded else { return }
        loaded = true
        now = .now
        pickedTime = now
        carbs = initialCarbs > 0 ? (initialCarbs * 10).rounded() / 10 : nil
        // Capteur déclaré défaillant : sa mesure n'est pas reprise, comme dans l'écran Repas.
        if loop?.sensorFaultySince == nil,
           let fresh = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading, now: now) {
            glucose = BolusPreview.roundedGlucose(fresh, unit: store.settings.glucoseUnit)
            glucoseFromSensor = true
        }
        reading = await ActiveInsulin.currentReading(store: store, loop: loop)
    }

    private var startSection: some View {
        Section {
            field("Glycémie de départ", unit: store.settings.glucoseUnit.label, value: Binding(
                get: { glucose },
                set: { glucose = $0; glucoseFromSensor = false }
            ))
            DatePicker("Heure", selection: $pickedTime, displayedComponents: .hourAndMinute)
        } header: {
            Text("Départ")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(glucose == nil ? "Pas de mesure récente du capteur : saisis une glycémie."
                     : glucoseFromSensor ? "Glycémie reprise du capteur, modifiable." : "Glycémie saisie à la main.")
                if !Calendar.current.isDate(start, inSameDayAs: now) {
                    Text("Heure déjà passée : la simulation porte sur demain.")
                }
            }
        }
    }

    private var mealSection: some View {
        Section {
            field("Glucides", unit: "g", value: $carbs)
            field("Insuline", unit: "U", value: Binding(get: { units ?? dose?.total }, set: { units = $0 }))
            LabeledContent("Dose que calculerait l'écran Repas", value: dose.map { "\($0.total.fr(store.settings.bolusDigits)) U" } ?? "—")
            if dose?.isWithheld == true {
                Text("Pas de bolus : glycémie sous le seuil ou resucrage, comme dans l'écran Repas.")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
            if dose?.isCapped == true {
                Text("Calcul ramené au bolus maximal.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if units != nil {
                Button("Reprendre la dose calculée") { units = nil }
                    .font(.footnote)
            }
            HStack {
                Text("Décalage de l'insuline")
                Spacer()
                TextField("0", value: Binding(get: { leadMinutes }, set: { leadMinutes = min(max($0, 0), 180) }), format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
                    .focused($keyboardFocused)
                Text("min").foregroundStyle(.secondary)
            }
            Picker("Insuline", selection: $insulinAfterMeal) {
                Text("Avant le repas").tag(false)
                Text("Après le repas").tag(true)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Repas simulé")
        }
    }

    private func activeSection(_ output: MealSimulation.Output) -> some View {
        Section {
            Toggle("Partir de zéro", isOn: $startsFromZero)
            if !startsFromZero {
                LabeledContent(reading?.usesEstimate == true ? "Insuline active estimée" : "Insuline active",
                               value: output.activeInsulin.map { "\(ActiveInsulinDisplay.shown($0).fr(2)) U" } ?? "—")
                LabeledContent("Glucides actifs", value: "\(output.activeCarbs.fr(0)) g")
            }
        } header: {
            Text("En cours à l'heure choisie")
        } footer: {
            if startsFromZero {
                Text("La courbe ignore l'insuline et les glucides en cours. La dose de l'écran Repas en tient toujours compte.")
            }
        }
    }

    private func field(_ title: String, unit: String, value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("—", value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .focused($keyboardFocused)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

/// Bouton « Simuler » de l'écran Repas, autonome (son état et sa feuille) pour ne pas alourdir `MealView`.
struct SimulateMealSection: View {
    let carbs: Double
    let resugar: Bool
    @State private var showing = false

    var body: some View {
        Section {
            Button {
                showing = true
            } label: {
                Label("Simuler", systemImage: MenuScreen.simulator.symbol)
            }
            .sheet(isPresented: $showing) {
                NavigationStack {
                    SimulatorView(initialCarbs: carbs, resugar: resugar)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Fermer") { showing = false }
                            }
                        }
                }
            }
        }
    }
}
