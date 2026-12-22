// Écran Repas : glycémie du capteur ou au doigt (sorti de MealView.swift).
import SwiftUI
import UserNotifications

extension MealView {
    /// Une glycémie a été tapée : elle peut être enregistrée seule.
    var hasManualGlucose: Bool { glucose != nil && !glucoseFromSensor }

    /// Dernière mesure du capteur (Loop ou LibreLinkUp) de moins de 15 min.
    var freshSensorReading: GlucoseReading? {
        // Capteur déclaré défaillant : ses valeurs ne sont ni proposées ni reprises.
        guard sensorFaultySince == nil else { return nil }
        return BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading)
    }

    /// Reprend la mesure du capteur, sauf si une glycémie saisie à la main est encore dans le champ. Champ vide : le
    /// capteur est toujours repris (une saisie effacée bloquait la reprise, et donc le bolus).
    func fillGlucoseFromSensor(force: Bool = false) {
        guard store.settings.tracksGlucose, force || !glucoseIsManual || glucose == nil,
              let reading = freshSensorReading else { return }
        glucose = BolusPreview.roundedGlucose(reading, unit: store.settings.glucoseUnit)
        if force { glucoseEntry.cancel() }
        glucoseFromSensor = true
        glucoseIsManual = false
    }

    /// Capteur déclaré défaillant : une glycémie manuelle de plus de 15 min est effacée (aucune dose calculée dessus).
    func expireManualGlucoseIfNeeded() {
        guard sensorFaultySince != nil, glucose != nil else { return }
        let age = manualGlucoseAt.map { Date.now.timeIntervalSince($0) } ?? .infinity
        guard age > 15 * 60 else { return }
        expiredManualGlucoseAt = manualGlucoseAt
        glucose = nil
        manualGlucoseAt = nil
        manualGlucoseLogged = false
        glucoseFromSensor = false
        glucoseIsManual = false
    }

    /// Repas plus petit que ce que Loop a déjà envoyé (validé en conception) : aucun bolus, alerte avec
    /// le choix de couper la basale ou non (repas long, d'autres plats peuvent arriver). Sans réponse, Loop garde son
    /// pilotage habituel (coupure si la prévision baisse).
    @ViewBuilder
    func excessCard(_ excess: Double) -> some View {
        let carbs = (excess * store.settings.carbRatio(at: .now)).rounded(.up)
        VStack(alignment: .leading, spacing: 8) {
            Label("\(excess.fr(1)) U de trop pour ce repas : prévois \(carbs.fr(0)) g de glucides si ta glycémie baisse.",
                  systemImage: "exclamationmark.octagon.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.danger)
            if let excessMessage {
                Text(excessMessage).font(.footnote)
            } else {
                Button {
                    guard let loop, !handlingExcess else { return }
                    handlingExcess = true
                    Task {
                        excessMessage = await loop.suspendBasalForExcess(units: excess)
                        handlingExcess = false
                    }
                } label: {
                    Label(handlingExcess ? "Coupure en cours…" : "Couper la basale", systemImage: "pause.circle.fill")
                }
                .disabled(handlingExcess)
                Button {
                    MealFollowUpReminder.schedule()
                    excessMessage = "Rien n'est coupé. Rappel dans 30 min pour saisir la suite du repas."
                } label: {
                    Label("Ne rien couper, d'autres plats arrivent", systemImage: "fork.knife")
                }
                Text("Sans réponse, Loop garde son pilotage habituel : il baisse ou coupe la basale si la glycémie prévue descend.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Coupure de basale demandée après une glycémie basse saisie à la main (capteur déclaré défaillant).
    func cutBasalForLowGlucose() {
        guard let loop, !cuttingBasal else { return }
        cuttingBasal = true
        Task {
            let error = await loop.setTempBasal(unitsPerHour: 0, duration: 30 * 60)
            cuttingBasal = false
            basalCutMessage = error.map { "La basale n'a pas été coupée : \($0)" }
                ?? "Basale coupée pour 30 min. Resucre-toi et refais une mesure au doigt dans 15 min."
        }
    }

    /// Glycémie tapée à la main : même valeur dans la carte Glycémie et dans la carte « Capteur défaillant ».
    var manualGlucoseBinding: Binding<Double?> {
        Binding(
            get: { glucoseEntry.displayed(confirmed: glucose) },
            set: { glucoseEntry.type($0, confirmed: glucose) }
        )
    }

    /// « Valider » : la valeur tapée devient la glycémie de l'écran. Les alertes et le calcul réagissent à partir d'ici.
    func commitGlucoseEntry() {
        guard glucoseEntry.isPending else { return }
        let value = glucoseEntry.take()
        glucose = value
        glucoseFromSensor = false
        glucoseIsManual = value != nil
        manualGlucoseAt = value == nil ? nil : .now
        manualGlucoseLogged = false
        expiredManualGlucoseAt = nil
    }

    /// Mesure tapée, pas encore validée : le dire, et permettre d'annuler.
    func pendingGlucoseControls(_ title: String, confirm: @escaping () -> Void) -> AnyView {
        guard glucoseEntry.value != nil else { return AnyView(EmptyView()) }
        return AnyView(Group {
            Text("Mesure pas encore validée : rien n'en tient compte.")
                .font(.caption)
                .foregroundStyle(.orange)
            HStack {
                Button(title) {
                    confirm()
                    keyboardFocused = false
                }
                .buttonStyle(SoftButtonStyle(filled: true))
                Button("Annuler") {
                    glucoseEntry.cancel()
                    keyboardFocused = false
                }
                .buttonStyle(SoftButtonStyle())
            }
        })
    }

    /// Saisie de la glycémie au doigt, en haut de Principal, tant que le capteur est déclaré défaillant.
    var manualGlucoseEntry: some View {
        let unit = store.settings.glucoseUnit
        return VStack(alignment: .leading, spacing: 6) {
            Text("Glycémie au doigt")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("Saisir", value: manualGlucoseBinding, format: .number)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 40, weight: .heavy, design: .rounded))
                    .focused($keyboardFocused)
                    .frame(maxWidth: 150)
                Text(unit.label)
                    .font(.headline)
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                if let glucose, !glucoseEntry.isPending {
                    GlucoseStatusPill(value: glucose, settings: store.settings)
                }
            }
            if let expired = expiredManualGlucoseAt {
                Label("La mesure de \(expired.formatted(date: .omitted, time: .shortened)) a plus de 15 min : refais-en une.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let at = manualGlucoseAt, glucose != nil {
                Text(manualGlucoseLogged ? "Mesure de \(at.formatted(date: .omitted, time: .shortened)) enregistrée, valable 15 min pour une dose."
                                         : "Mesure de \(at.formatted(date: .omitted, time: .shortened)), valable 15 min pour une dose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            pendingGlucoseControls("Enregistrer cette mesure") {
                commitGlucoseEntry()
                guard let glucose else { return }
                store.addManualReading(glucose, unit: unit, at: manualGlucoseAt ?? .now)
                manualGlucoseLogged = true
            }
            if result.isLowGlucose, loop?.pilotsRealPump == true {
                Button {
                    cutBasalForLowGlucose()
                } label: {
                    Label(cuttingBasal ? "Coupure en cours…" : "Couper la basale 30 min", systemImage: "pause.circle.fill")
                }
                .foregroundStyle(.red)
                .disabled(cuttingBasal)
            }
        }
    }

    var glucoseSection: some View {
        let unit = store.settings.glucoseUnit
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                OverlineText("Glycémie")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("—", value: manualGlucoseBinding, format: .number)
                        .keyboardType(.decimalPad)
                        .font(.system(size: 52, weight: .heavy, design: .rounded))
                        .fixedSize()
                        .focused($keyboardFocused)
                    Text(unit.label)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    if let glucose, !glucoseEntry.isPending {
                        GlucoseStatusPill(value: glucose, settings: store.settings)
                    }
                }
                // Le grand chiffre passé sous le titre : la barre du haut prend le relais tout de suite.
                .modifier(ScrollVisibility(visible: $glucoseCardVisible))
                if let glucose {
                    GlucoseGauge(value: glucose, settings: store.settings)
                }
                pendingGlucoseControls("Valider cette mesure", confirm: commitGlucoseEntry)
            }
            .padding(.vertical, 6)
            .onAppear { glucoseCardVisible = true }
            .onDisappear { glucoseCardVisible = false }

            if let reading = freshSensorReading {
                let minutes = Int(Date.now.timeIntervalSince(reading.date) / 60)
                let arrow = libre.current.map { abs($0.reading.date.timeIntervalSince(reading.date)) < 120 ? " \($0.trendArrow)" : "" } ?? ""
                Button {
                    fillGlucoseFromSensor(force: true)
                } label: {
                    HStack {
                        Label(
                            "Capteur : \(store.settings.formatGlucose(reading.value(in: unit)))\(arrow)",
                            systemImage: glucoseFromSensor ? "checkmark.circle.fill" : "sensor.tag.radiowaves.forward"
                        )
                        Spacer()
                        Text(minutes < 1 ? "à l'instant" : "il y a \(minutes) min")
                            .font(.caption)
                            .foregroundStyle(minutes > 10 ? .orange : .secondary)
                    }
                }
                .disabled(glucoseFromSensor)
            } else if sensorFaultySince != nil {
                if let expired = expiredManualGlucoseAt {
                    Label("La mesure de \(expired.formatted(date: .omitted, time: .shortened)) a plus de 15 min : refais une mesure au doigt avant de calculer une dose.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if let at = manualGlucoseAt, glucose != nil {
                    Label("Mesure au doigt de \(at.formatted(date: .omitted, time: .shortened)), valable 15 min pour une dose.", systemImage: "hand.point.up.left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Capteur déclaré défaillant : saisis ta glycémie mesurée au doigt.", systemImage: "hand.point.up.left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("Pas de mesure récente du capteur : saisis ta glycémie.", systemImage: "sensor.tag.radiowaves.forward")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                // Rappel de la basale au stylo : sans objet avec une pompe.
                let basal = store.settings.basalReminder.trimmingCharacters(in: .whitespaces)
                if !pumpConnected {
                    // Profil de basale de la pompe s'il est saisi ; sinon le rappel écrit à la main.
                    if !store.settings.basalProfile.isEmpty {
                        Text("Basale : \(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(1)) U / 24 h (profil de la pompe)")
                            .font(.caption)
                    } else if let items = loop?.therapy().basal, !items.isEmpty {
                        // Basale réglée dans Loop.
                        let segments = items.map { BasalSegment(startMinutes: $0.startMinutes, unitsPerHour: $0.unitsPerHour) }
                        Text("Basale : \(BasalSchedule.dailyTotal(segments).fr(1)) U / 24 h (réglée dans Loop)")
                            .font(.caption)
                    } else {
                        Text(basal.isEmpty ? "Basale : à indiquer dans Configuration" : "Basale : \(basal)")
                            .font(.caption)
                    }
                }
                Text(glucoseIsManual
                     ? "Glycémie saisie à la main : elle est ajoutée au graphique de l'onglet Suivi. Touche la ligne Capteur pour reprendre sa mesure."
                     : "Reprise automatiquement du capteur. Tape une valeur pour la saisir à la main (glycémie capillaire, par exemple).")
                    .font(.caption2)
            }
        }
    }
}
