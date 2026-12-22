// Réglages : basale, ratio, correction, plage et pompe (sorti de SettingsView.swift).
import SwiftUI
import ActivityKit

// MARK: - Pages des réglages (sections de la v2, inchangées)

struct BasalSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        // Loop utilisé : la basale est celle de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Section {
            NavigationLink {
                BasalProfileView()
            } label: {
                LabeledContent(
                    "Profil de basale",
                    value: store.settings.basalProfile.isEmpty
                        ? "Non saisi"
                        : "\(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(2)) U / 24 h"
                )
            }
            if owned {
                LoopOwnedNote()
            } else {
                NavigationLink {
                    BasalProgramsView()
                } label: {
                    LabeledContent(
                        "Basales programmées chaque jour",
                        value: store.settings.basalPrograms.filter(\.isActive).isEmpty ? "Aucune" : "\(store.settings.basalPrograms.filter(\.isActive).count)"
                    )
                }
            }
            TextField("ex. 0,8 U/h ou 18 U par jour", text: $store.settings.basalReminder)
        } header: {
            Text(owned ? "Basale de Loop" : "Basale")
        } footer: {
            Text(owned ? "Le profil est le programme de basale de Loop, celui que suit la pompe : il se modifie dans les réglages de Loop. Il ajoute la basale aux graphiques et au total d'insuline. Le texte libre est un rappel affiché en petit sous la glycémie, en haut de l'écran Repas." : "Le profil ajoute la basale aux graphiques et au total d'insuline ; les basales temporaires et les suspensions se saisissent dans Journée. Le texte libre est un rappel affiché en petit sous la glycémie, en haut de l'écran Repas.")
        }
    }
}

struct RatioSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        // Loop utilisé : le ratio est celui de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Section {
            Group {
            NumberRow(title: store.settings.carbRatioSegments.isEmpty ? "1 U couvre" : "Dès 0 h, 1 U couvre",
                      value: $store.settings.carbRatio, unit: "g")
            ForEach($store.settings.carbRatioSegments) { $segment in
                HStack {
                    Text("Dès")
                    // Menu sans bordure, pas un Picker : un Picker capte le toucher de toute la ligne,
                    // et la case des grammes devenait impossible à modifier.
                    Menu {
                        Picker("Début", selection: $segment.startMinutes) {
                            // Heures libres, plus la sienne : deux plages ne peuvent pas commencer à la même heure.
                            let taken = Set(store.settings.carbRatioSegments.filter { $0.id != segment.id }.map(\.startMinutes))
                            ForEach(Array(stride(from: 30, to: 24 * 60, by: 30)).filter { !taken.contains($0) }, id: \.self) {
                                Text(timeLabel($0)).tag($0)
                            }
                        }
                    } label: {
                        Text(timeLabel(segment.startMinutes))
                            .fixedSize()
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    TextField("0", value: $segment.grams, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("g").foregroundStyle(.secondary)
                }
            }
            .onDelete { store.settings.carbRatioSegments.remove(atOffsets: $0) }
            .deleteDisabled(owned)
            if !owned {
                Button {
                    addSegment()
                } label: {
                    Label("Ajouter une plage", systemImage: "plus.circle")
                }
                .disabled(store.settings.carbRatioSegments.count >= 47)
            }
            }
            .disabled(owned)
            if owned { LoopOwnedNote() }
            GuardrailNote(field: .carbRatio, findings: LoopGuardrails.check(store.settings))
        } header: {
            Text("Ratio insuline / glucides")
        } footer: {
            Text("Grammes de glucides couverts par 1 U. Exemple : avec 10, un repas de 60 g donne 6 U. Chaque ratio s'applique jusqu'à la plage suivante, d'après l'heure où le repas est saisi (comme dans Loop). Avec Loop, ce sont les plages de Loop : elles se modifient dans ses réglages. Sans Loop, glisse vers la gauche pour supprimer une plage.")
        }
        .onChange(of: store.settings.carbRatioSegments.map(\.startMinutes)) { normalize() }
    }

    /// Nouvelle plage à la première heure libre après la dernière, avec le même ratio : il reste à saisir l'heure et
    /// la valeur.
    private func addSegment() {
        let settings = store.settings
        let last = settings.carbRatioSchedule.last ?? CarbRatioSegment(startMinutes: 0, grams: settings.carbRatio)
        let taken = Set(settings.carbRatioSegments.map(\.startMinutes))
        guard let start = stride(from: last.startMinutes + 60, to: 24 * 60, by: 30).first(where: { !taken.contains($0) })
                ?? stride(from: 30, to: 24 * 60, by: 30).first(where: { !taken.contains($0) }) else { return }
        store.settings.carbRatioSegments.append(CarbRatioSegment(startMinutes: start, grams: last.grams))
    }

    /// Plages triées, une seule par heure de début (la première saisie est gardée).
    private func normalize() {
        var seen = Set<Int>()
        let sorted = store.settings.carbRatioSegments
            .sorted { $0.startMinutes < $1.startMinutes }
            .filter { $0.startMinutes > 0 && seen.insert($0.startMinutes).inserted }
        if sorted != store.settings.carbRatioSegments { store.settings.carbRatioSegments = sorted }
    }
}

struct CorrectionSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        let unit = store.settings.glucoseUnit.label
        // Loop utilisé : cible et sensibilité sont celles de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Section {
            Picker("Unité", selection: Binding(
                get: { store.settings.glucoseUnit },
                set: { store.settings.setGlucoseUnit($0) }
            )) {
                ForEach(GlucoseUnit.allCases) { unit in
                    Text(unit.label).tag(unit)
                }
            }
            Group {
                NumberRow(title: "Glycémie cible", value: $store.settings.targetGlucose, unit: unit)
                NumberRow(title: "1 U fait baisser de", value: $store.settings.sensitivity, unit: unit)
            }
            .disabled(owned)
            if owned { LoopOwnedNote() }
        } header: {
            Text("Correction")
        } footer: {
            Text("Correction = (glycémie − cible) ÷ sensibilité. Sous la cible, elle est négative et réduit le bolus repas.")
        }
    }
}

struct RangeSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        let unit = store.settings.glucoseUnit.label
        Section {
            NumberRow(title: "Bas de la plage", value: $store.settings.rangeLow, unit: unit)
            NumberRow(title: "Haut de la plage", value: $store.settings.rangeHigh, unit: unit)
        } header: {
            Text("Plage cible des graphiques")
        } footer: {
            Text("Zone verte des graphiques de glycémie de l'onglet Suivi (par défaut 70 à 180 mg/dL). Le temps passé dans la plage est calculé avec ces valeurs. Le haut de la plage déclenche aussi l'alerte « Trop haut après le repas » : ces mêmes deux valeurs se règlent aussi dans Alertes › Seuils d'alerte.")
        }
    }
}

struct PumpSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    private let steps: [Double] = [0.01, 0.025, 0.05, 0.1, 0.5, 1]

    /// Gluciprote dans Loop, ou Gluciprote seule sur l'iPhone où Loop tourne (signe de vie de moins de 24 h) :
    /// la durée d'action vient de l'historique daté de Loop (`LoopTherapySync.adopt`).
    private var followsLoop: Bool {
        loop != nil || HealthSync.inLoopHeartbeat.map { Date.now.timeIntervalSince($0) < 86_400 } == true
    }


    var body: some View {
        @Bindable var store = store
        Section {
            Picker("Incrément du bolus", selection: $store.settings.bolusStep) {
                ForEach(steps, id: \.self) { step in
                    Text("\(step.fr(3)) U").tag(step)
                }
            }
        } header: {
            Text("Pompe")
        } footer: {
            Text("Le bolus proposé est arrondi à cet incrément, vers le bas.")
        }

        Section {
            if followsLoop {
                LabeledContent("Durée d'action", value: Settings.hoursText(store.settings.insulinDurationHours))
            } else {
                // Chaque changement est daté : il vaut pour les bolus faits à partir de maintenant.
                Picker("Durée d'action", selection: Binding(
                    get: { store.settings.insulinDurationHours },
                    set: { store.settings.setInsulinDuration(hours: $0) })) {
                    ForEach(Array(stride(from: 3.0, through: 8, by: 0.5)), id: \.self) { hours in
                        Text(Settings.hoursText(hours)).tag(hours)
                    }
                }
            }
            ForEach(Array(store.settings.insulinActions.reversed().enumerated()), id: \.offset) { _, entry in
                LabeledContent(entry.date == .distantPast ? "Au début" : entry.date.formatted(date: .numeric, time: .shortened),
                               value: Settings.hoursText(entry.durationMinutes / 60))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Insuline active")
        } footer: {
            if followsLoop {
                Text("C'est le réglage de Loop, le même partout : Loop, Gluciprote, prévisions et doses automatiques.\nIl se change dans les réglages de Loop › Durée d'action de l'insuline.\nChaque bolus garde la durée en vigueur quand il a été fait.")
            } else {
                Text("Durée pendant laquelle un bolus agit encore : elle dépend de l'insuline prescrite.\nUn changement vaut pour les bolus faits à partir de maintenant ; les précédents gardent leur durée.")
            }
        }
    }
}
