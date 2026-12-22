// Réglages : notifications, Santé et alertes (sorti de SettingsView.swift).
import SwiftUI
import ActivityKit

/// Page Alertes (V103, un seul endroit) : bilan mensuel et, seulement si une montre alimente Santé, alertes santé.
struct NotificationsSection: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Bilan mensuel", isOn: $store.settings.monthlyReview)
        } footer: {
            Text("Le 1er du mois à 10 h, une notification ouvre ton bilan du mois écoulé.")
        }

        // Sans mesure de la montre dans Santé, rien à surveiller : le réglage n'existe pas.
        if !HealthVitals.shared.present(settings: store.settings).isEmpty {
            Section {
                Toggle("Alertes santé", isOn: $store.settings.healthAlerts)
                    .onChange(of: store.settings.healthAlerts) { _, enabled in
                        if enabled { Task { await monitor.requestAuthorization() } }
                    }
            } footer: {
                Text("Cœur au repos inhabituel, oxygène bas la nuit ou événement signalé par la montre : une notification au plus par jour. Ce sont des informations, jamais des consignes de soin.")
            }
        }
    }
}

/// Configuration › Santé.
struct HealthSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let health: HealthSync

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Écrire dans Santé", isOn: $store.settings.writeEnabled)
                .onChange(of: store.settings.writeEnabled) { _, enabled in
                    guard enabled else { return }
                    Task {
                        await health.requestAuthorization()
                        await health.run(store: store, loop: loop)
                    }
                }
            if store.settings.writeEnabled {
                switch health.role {
                case .writer:
                    LabeledContent("Rôle", value: "Écrivain")
                case .readOnly(let reason):
                    LabeledContent("Rôle", value: "Lecture seule")
                    // Ce qu'il faut faire sur ce téléphone : l'écriture se règle dans Gluciprote de Loop.
                    Text(reason).font(.caption).foregroundStyle(Theme.muted)
                }
                LabeledContent("Accès", value: accessText)
                // Le poids (3.15) se demande à part : les autres écritures continuent en attendant.
                if health.access == .notDetermined || health.weightAccessNotDetermined {
                    Button("Autoriser l'accès à Santé") {
                        Task {
                            await health.requestAuthorization()
                            await health.run(store: store, loop: loop)
                        }
                    }
                } else if health.access == .denied || health.access == .partial {
                    // iOS ne repose pas la question : l'accès se rouvre dans les réglages de Santé.
                    Text("À autoriser dans Réglages › Santé › Accès et appareils › Gluciprote.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                if let lastRun = health.lastRun {
                    LabeledContent("Dernier passage", value: lastRun.formatted(date: .abbreviated, time: .shortened))
                }
                if health.deferredCount > 0 {
                    LabeledContent("Modifications en attente", value: "\(health.deferredCount)")
                }
                if health.deletionsSuspended {
                    Label(HealthSync.deletionsSuspendedMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
                if let error = health.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
            }
        } header: {
            Text("Écriture")
        } footer: {
            Text("Glucides, protéines, lipides et calories des repas, bolus, basales, glycémies et pesées partent dans Santé, tout l'historique compris. Ce qui y est déjà (écrit par Loop ou une autre app) n'est pas écrit une deuxième fois. Une modification ou une suppression dans Gluciprote est reportée dans Santé.")
        }

        if store.settings.writeEnabled && health.foreignGlucoseDetected {
            Section {
                Label("Une autre app écrit déjà des glycémies dans Santé. Gluciprote n'y écrit plus les siennes, pour qu'elles ne soient pas comptées deux fois.", systemImage: "drop.triangle.fill")
                    .foregroundStyle(Theme.warning)
            } header: {
                Text("Glycémies")
            }
        }

        Section {
            Toggle("Lire l'activité", isOn: $store.settings.readEnabled)
                .onChange(of: store.settings.readEnabled) { _, enabled in
                    if enabled {
                        Task {
                            await health.requestAuthorization()
                            await HealthVitals.shared.refresh(settings: store.settings)
                        }
                    }
                }
        } header: {
            Text("Lecture")
        } footer: {
            Text("Entraînements, pas, énergie active et, si une montre ou un appareil les enregistre, cœur, sommeil, oxygène, respiration, température et tension, pour les analyses. Santé ne dit pas si la lecture est autorisée : si rien n'apparaît, vérifie dans Réglages › Santé › Accès et appareils.")
        }
        .task { health.refreshStatus(loop: loop) }
    }

    private var accessText: String {
        switch health.access {
        case .unavailable: "Santé indisponible sur cet appareil"
        case .notDetermined: "Non demandé"
        case .denied: "Accès refusé"
        case .partial: "Accès refusé en partie"
        case .authorized: "Autorisé"
        }
    }
}

/// Configuration › Prévisions et alertes.
struct AlertsSection: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor
    @Environment(\.loopBridge) private var loop

    private func preBolus(_ moment: MealMoment) -> Binding<Bool> {
        Binding(get: { store.settings.preBolusMoments.contains(moment) },
                set: { on in
                    store.settings.preBolusMoments.removeAll { $0 == moment }
                    if on { store.settings.preBolusMoments.append(moment) }
                })
    }

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Alertes de prévision", isOn: $store.settings.forecastAlerts)
                .onChange(of: store.settings.forecastAlerts) { _, enabled in
                    if enabled { Task { await monitor.requestAuthorization() } }
                }
            Button("Tester une alerte") {
                Task { await monitor.sendTest() }
            }
            if let lastCheck = monitor.lastCheck {
                LabeledContent("Dernière vérification", value: lastCheck.formatted(date: .omitted, time: .shortened))
            }
        } footer: {
            Text("Gluciprote prévoit les 3 prochaines heures (capteur, glucides en cours, insuline active) et prévient, avec un son, une vibration et un bandeau, s'il voit venir une hypo (sous \(store.settings.formatGlucose(store.settings.glucoseUnit.hypoThreshold))), une hyper (au-dessus de \(store.settings.formatGlucose(250 * store.settings.glucoseUnit.fromMgdl))), ou une glycémie qui monte ou descend anormalement vite. Une même alerte ne revient pas avant une heure.\n\nLe son de chaque alerte se règle dans la page Alertes.")
        }

        if loop != nil {
            Section {
                ForEach([MealMoment.breakfast, .lunch, .dinner]) { moment in
                    Toggle(moment.title, isOn: preBolus(moment))
                }
            } header: {
                Text("Heure du bolus (boucle ouverte)")
            } footer: {
                Text("À partir de 30 min avant l'heure du repas, ta glycémie est vérifiée toutes les 5 min, et l'alerte part au bon moment : 30 min avant si elle est haute, plus près du repas si elle est normale, au moment du repas si elle est sous 90 ou baisse. Elle donne la dose, sur ton repas préparé ou tes glucides habituels. Si elle n'a pas pu partir (Loop fermé), un rappel sonne à l'heure du repas. Jamais entre 0 h et 6 h. Heures : Configuration › Heures des repas.")
            }
        }

        Section {
            Label("App ouverte : vérification toutes les 5 minutes.", systemImage: "iphone")
            Label("App fermée : iOS réveille Gluciprote environ toutes les 2 h, plus rarement si la batterie est faible ou si l'app n'a pas servi depuis longtemps.", systemImage: "moon.zzz")
            Label("Les alarmes du capteur FreeStyle Libre restent la référence : garde-les activées.", systemImage: "exclamationmark.shield")
        } header: {
            Text("À savoir")
        }
        .font(.subheadline)
    }
}

/// Interrupteur « Alertes » : le même que dans les réglages de Loop. Depuis la v100 (point 10), il n'est
/// plus dans le menu ☰ : il se trouve seulement dans la page Alertes (`AlertsSettingsPage`).
struct AlertsMuteSettingsSection: View {
    let loop: GlucoprotLoopBridge
    @State private var status: String?
    @State private var choosing = false
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            Toggle(isOn: Binding(get: { status == nil }, set: { on in
                if on { loop.unmuteAlerts(); refresh() } else { choosing = true }
            })) {
                SettingsRow(title: "Alertes", symbol: status == nil ? "bell" : "bell.slash",
                            color: status == nil ? Theme.warning : Theme.danger,
                            soft: status == nil ? Theme.warningSoft : Theme.dangerSoft, value: "")
            }
            if let status {
                Text(status).font(.callout.weight(.semibold)).foregroundStyle(Theme.danger)
            }
        }
        .confirmationDialog("Couper les alertes", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(loop.alertsMuteChoices, id: \.id) { choice in
                Button(choice.label) { loop.muteAlerts(choice: choice.id); refresh() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Plus aucune alerte ne sonnera (pompe, capteur, Loop, repas), sauf celles d'hypo : glycémie basse, basse prévue, chute rapide. Elles reviennent seules à la fin de la durée choisie.")
        }
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private func refresh() { status = loop.alertsMuteStatus }
}
