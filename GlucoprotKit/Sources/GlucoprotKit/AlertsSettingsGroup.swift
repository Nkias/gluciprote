import SwiftUI

// Groupe « Alertes » des Réglages (point 63 de la v99, L9-T3) : le mode « Toutes / Essentielles », puis la coupure
// existante `AlertsMuteSettingsSection`, inchangée ; v100 point 10 : seuils d'alerte et alertes programmées (AlertsOverview). Le mode est écrit dans l'App Group sous la clé de
// `AlertsModeStore` (LoopV4Kit, que GlucoprotKit n'importe pas) pour que Loop et Gluciprote lisent le même ;
// le filtre lui-même est l'affaire de L9-T2.

enum AlertsModeSetting {
    static let key = "loopv4.alertsMode"
    static let didChange = Notification.Name("LoopV4AlertsModeDidChange")
    static let choices: [(id: String, label: String)] = [("all", "Toutes"), ("essential", "Essentielles")]

    /// Valeur absente ou illisible : « Toutes », jamais moins d'alertes.
    static func current(_ defaults: UserDefaults? = UserDefaults(suiteName: AppGroup.identifier)) -> String {
        let raw = defaults?.string(forKey: key)
        return choices.contains { $0.id == raw } ? raw! : "all"
    }

    static func label(for id: String) -> String { choices.first { $0.id == id }?.label ?? "Toutes" }

    static func set(_ id: String, defaults: UserDefaults? = UserDefaults(suiteName: AppGroup.identifier)) {
        guard choices.contains(where: { $0.id == id }) else { return }
        defaults?.set(id, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// « Essentielles · coupées jusqu'à 7 h » : le mode, puis la coupure en cours si elle existe.
    static func summary(mode: String, muteStatus: String?) -> String {
        guard let muteStatus, let first = muteStatus.first else { return label(for: mode) }
        return label(for: mode) + " · " + first.lowercased() + muteStatus.dropFirst()
    }
}

struct AlertsSettingsPage: View {
    let loop: GlucoprotLoopBridge?
    var focus: String? = nil
    var modal = false
    @Environment(\.dismiss) private var dismiss
    @Environment(AlertMonitor.self) private var alertMonitor: AlertMonitor?
    @State private var messages = AlertInbox.unread
    @State private var detail: ForecastAlert?
    @State private var clock = Date.now
    @State private var mode = AlertsModeSetting.current()
    /// Présent quand la page s'ouvre dans les Réglages ; absent depuis le menu ☰ (relu alors dans `Glucoprot.shared`).
    @Environment(Store.self) private var environmentStore: Store?

    private var store: Store? { environmentStore ?? Glucoprot.shared?.store }

    var body: some View {
        let active = (alertMonitor ?? Glucoprot.shared?.monitor)?.displayed(at: clock) ?? []
        List {
            if let review = loop?.pumpReviewSection(focus: focus) { review }
            if !active.isEmpty {
                Section("Alertes en cours") {
                    ForEach(active) { alert in
                        Button { detail = alert } label: { AlertRow(alert: alert) }
                    }
                }
            }
            AlertInboxBanner(messages: AlertReviewIndex.distinct(messages, active: active))
            Section {
                Picker("Mode", selection: $mode) {
                    ForEach(AlertsModeSetting.choices, id: \.id) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, new in AlertsModeSetting.set(new) }
            } header: {
                Text("Mode")
            } footer: {
                Text("Toutes : toutes les alertes. Essentielles : seules sonnent l'hypo, l'hyper qui dure, les doses qui attendent un geste, les pannes d'appareil et les rappels de repas. Les informations restent dans le journal des alertes.")
            }
            if let loop, !loop.alertsMuteChoices.isEmpty {
                Section {
                    AlertsMuteSettingsSection(loop: loop)
                } footer: {
                    Text("L'interrupteur des alertes se trouve ici seulement. Coupées ici, elles le sont partout. Les alertes d'hypo sonnent toujours.")
                }
            }
            AlertThresholdsSections(loop: loop, store: store)
            ScheduledAlertsSection(loop: loop)
        }
        .themedList()
        .scrollDismissesKeyboard(.interactively)
        .alertInboxUpdates($messages)
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { clock = $0 }
        .sheet(item: $detail) { alert in
            if let store { AlertDetailView(alert: alert).environment(store) }
        }
        .toolbar {
            if modal {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
            }
        }
        .navigationTitle("Alertes")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { mode = AlertsModeSetting.current() }
    }
}

/// Section « Seuils d'alerte » : tous les seuils au même endroit. Un seul réglage existe vraiment pour les alertes de
/// Gluciprote, la plage cible (le haut de la plage déclenche « Trop haut après le repas ») : il se règle ici et dans
/// Configuration sur la même valeur. Les limites de l'Activité en direct renvoient à la page de Loop.
private struct AlertThresholdsSections: View {
    let loop: GlucoprotLoopBridge?
    let store: Store?

    var body: some View {
        Section {
            if let store {
                RangeThresholdRows(store: store)
            }
            if let page = loop?.liveActivitySettingsView() {
                NavigationLink {
                    page
                } label: {
                    SettingsRow(title: "Limites de l'Activité en direct", symbol: "lock.rectangle", color: Theme.accent,
                                soft: Theme.accentSoft, value: "")
                }
            }
        } header: {
            Text("Seuils d'alerte")
        } footer: {
            Text(AlertsOverview.liveActivityNote)
        }

        Section {
            ForEach(AlertsOverview.fixedThresholds(guardRules: loop?.hypoGuardRules ?? [])) { line in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.title).font(.body.weight(.semibold))
                        Spacer(minLength: 8)
                        if !line.value.isEmpty, line.id.hasPrefix("guard.") == false {
                            Text(line.value).font(.subheadline).foregroundStyle(Theme.muted)
                        }
                    }
                    if line.id.hasPrefix("guard.") {
                        Text(line.value).font(.footnote).foregroundStyle(Theme.muted)
                    }
                    Text(line.where_).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Autres seuils, en lecture")
        } footer: {
            Text("Ces seuils sont fixés dans le code. Ceux de la garde anti-hypo ont été choisis par l'utilisateur : ils ne changent pas sans son accord.")
        }
    }
}

/// Bas et haut de la plage cible : les mêmes réglages que Configuration › Plage cible des graphiques.
private struct RangeThresholdRows: View {
    @Bindable var store: Store

    var body: some View {
        let unit = store.settings.glucoseUnit.label
        NumberRow(title: "Bas de la plage cible", value: $store.settings.rangeLow, unit: unit)
        NumberRow(title: "Haut de la plage cible", value: $store.settings.rangeHigh, unit: unit)
        if !AlertsOverview.isValidRange(low: store.settings.rangeLow, high: store.settings.rangeHigh) {
            Text("Le bas de la plage doit rester sous le haut.")
                .font(.footnote)
                .foregroundStyle(Theme.danger)
        }
    }
}

/// Section « Alertes programmées » : en lecture, ce qui existe, ce qui le déclenche, et si cela sonne en « Essentielles ».
private struct ScheduledAlertsSection: View {
    let loop: GlucoprotLoopBridge?

    var body: some View {
        Section {
            ForEach(AlertsOverview.scheduledAlerts(guardRules: loop?.hypoGuardRules ?? [])) { line in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.title).font(.body.weight(.semibold))
                        Spacer(minLength: 8)
                        Text(line.ringsInEssential ? "Sonne en Essentielles" : "Toutes seulement")
                            .font(.caption)
                            .foregroundStyle(line.ringsInEssential ? Theme.warning : Theme.muted)
                    }
                    Text(line.trigger).font(.footnote).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Alertes programmées")
        } footer: {
            Text("Les alertes de Loop (pompe, capteur, doses qui attendent un geste, rappels de repas) suivent le même mode : seules sonnent en Essentielles les pannes d'appareil, les doses et les repas.")
        }
    }
}

/// Ligne d'état qui renvoie au groupe.
struct AlertsSettingsLink: View {
    let loop: GlucoprotLoopBridge?
    @State private var summary = ""
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationLink {
            AlertsSettingsPage(loop: loop)
        } label: {
            SettingsRow(title: "Alertes", symbol: "bell", color: Theme.warning, soft: Theme.warningSoft, value: summary)
        }
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AlertsModeSetting.didChange)) { _ in refresh() }
    }

    private func refresh() {
        summary = AlertsModeSetting.summary(mode: AlertsModeSetting.current(), muteStatus: loop?.alertsMuteStatus)
    }
}
