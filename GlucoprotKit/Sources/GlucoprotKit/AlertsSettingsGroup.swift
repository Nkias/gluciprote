import SwiftUI

// Groupe « Alertes » des Réglages (point 63 de la v99, L9-T3) : le mode « Toutes / Essentielles », puis la coupure
// existante `AlertsMuteSettingsSection`, inchangée. Le mode est écrit dans l'App Group sous la clé de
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
    @State private var mode = AlertsModeSetting.current()

    var body: some View {
        List {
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
                    Text("Le même interrupteur que « Alertes » dans le menu ☰ : coupées ici, elles le sont partout. Les alertes d'hypo sonnent toujours.")
                }
            }
        }
        .themedList()
        .navigationTitle("Alertes")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { mode = AlertsModeSetting.current() }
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
