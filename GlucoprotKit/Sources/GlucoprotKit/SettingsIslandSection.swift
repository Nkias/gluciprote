// Réglages : îlot (sorti de SettingsView.swift).
import SwiftUI
import ActivityKit

/// Configuration › Dynamic Island.
struct IslandSection: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.loopBridge) private var loop

    /// Loop actif sur ce téléphone : l'îlot est celui de Loop, Gluciprote n'affiche pas le sien.
    private var inLoop: Bool { NotificationRole.current == .bannersOnly }

    /// Résultat du dernier « Voir un aperçu » : nil tant qu'il n'a pas été touché.
    @State private var previewStarted: Bool?
    /// Feuille « Ajouter un îlot ».
    @State private var adding = false
    /// Dans Loop : copie du réglage de l'activité en direct de Loop (le connecteur n'est pas observable).
    @State private var loopIslandOn = false

    var body: some View {
        @Bindable var store = store
        if let loop {
            // Gluciprote dans Loop : l'îlot est l'activité en direct de Loop, qui affiche l'îlot choisi ici.
            loopSection(loop)
            layoutsSection
        } else {
            if store.settings.tracksGlucose {
                settingsSections
            } else {
                caloriesSection
            }
            // Sur l'iPhone de Loop aussi : « Mes îlots » est partagé, l'îlot de Loop affiche celui choisi ici.
            layoutsSection
            previewSection
        }
    }

    /// Gluciprote dans Loop : interrupteur de l'activité en direct de Loop et rythme de mise à jour.
    @ViewBuilder
    private func loopSection(_ loop: GlucoprotLoopBridge) -> some View {
        Section {
            Toggle("Dynamic Island", isOn: Binding {
                loopIslandOn
            } set: { enabled in
                loopIslandOn = enabled
                loop.liveActivityEnabled = enabled
            })
            Label("L'îlot est affiché par Loop : il se met à jour toutes les 5 min.", systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline)
            if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("Les activités en direct sont coupées pour Loop", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        } footer: {
            Text(store.settings.tracksGlucose
                 ? "Même réglage que Loop › Paramètres › Gestion des alertes › Activité en direct, où se règlent aussi la courbe et la ligne du bas."
                 : "Sans suivi du diabète, l'îlot montre l'îlot choisi dans « Mes îlots » (calories, protéines, pouls), sans glycémie ni courbe.")
        }
        .onAppear { loopIslandOn = loop.liveActivityEnabled }
    }

    /// « Mes îlots » : îlots proposés sur cet iPhone, celui affiché coché ; réordonner et supprimer avec « Modifier ».
    @ViewBuilder
    private var layoutsSection: some View {
        let settings = store.settings
        let shown = IslandLayouts.current(settings).id
        let layouts = settings.visibleIslandLayouts
        Section {
            ForEach(layouts) { layout in
                Button {
                    store.settings.showIsland(layout.id)
                    Task { await refresh() }
                } label: {
                    HStack {
                        MiniIsland(layout: layout, tracksGlucose: settings.tracksGlucose)
                        Spacer()
                        if layout.id == shown {
                            Image(systemName: "checkmark")
                                .font(.body.bold())
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
                .accessibilityLabel(layout.name)
                .accessibilityAddTraits(layout.id == shown ? .isSelected : [])
            }
            .onMove { from, to in
                store.settings.moveIslands(fromOffsets: from, toOffset: to)
                Task { await refresh() }
            }
            .onDelete { offsets in
                store.settings.deleteIslands(atOffsets: offsets)
                Task { await refresh() }
            }
            .deleteDisabled(layouts.count <= 1)
            Button {
                adding = true
            } label: {
                Label("Ajouter un îlot", systemImage: "plus.circle.fill")
            }
        } header: {
            HStack {
                Text("Mes îlots")
                Spacer()
                EditButton()
                    .font(.subheadline)
                    .textCase(nil)
            }
        } footer: {
            Text(loop != nil || inLoop
                 ? "Touche un îlot pour l'afficher dans l'îlot de Loop. Dans l'îlot déplié et sur l'écran verrouillé, la flèche passe au suivant."
                 : "Touche un îlot pour l'afficher. Dans l'îlot déplié et sur l'écran verrouillé, la flèche passe au suivant.")
        }
        .sheet(isPresented: $adding) {
            AddIslandSheet(tracksGlucose: settings.tracksGlucose) { layout in
                store.settings.addIsland(layout)
                Task { await refresh() }
            }
        }
    }

    /// Sans suivi du diabète : un seul interrupteur, l'îlot affiche les calories en permanence.
    /// Ni mode ni heures de repas, et jamais de notification (aucune autorisation demandée).
    @ViewBuilder
    private var caloriesSection: some View {
        @Bindable var store = store
        Section {
            Toggle("Dynamic Island", isOn: $store.settings.islandEnabled)
                .onChange(of: store.settings.islandEnabled) { _, enabled in
                    Task {
                        if enabled {
                            // Lecture des calories actives et au repos (Santé), puis premier affichage.
                            await health?.requestAuthorization()
                            await refresh()
                        } else {
                            await IslandController.shared.endAll()
                        }
                    }
                }
            // Activités en direct coupées : signalé une seule fois, dans la section de l'aperçu.
        } footer: {
            Text("Sans suivi du diabète, l'îlot affiche l'îlot choisi dans « Mes îlots », toujours sans glycémie ni insuline.")
        }
    }

    /// Aperçu de l'îlot avec un exemple fixe, utilisable sans suivi du diabète.
    @ViewBuilder
    private var previewSection: some View {
        Section {
            Button("Voir un aperçu") {
                previewStarted = nil
                Task {
                    let started = await IslandController.shared.startPreview()
                    previewStarted = started
                    guard started else { return }
                    // L'îlot de l'app au premier plan ne s'affiche pas : l'app passe d'elle-même en arrière-plan,
                    // après un court instant pour lire la confirmation. Appel privé d'iOS, accepté ici car
                    // Gluciprote est installée à la main (jamais sur l'App Store). L'aperçu reste protégé
                    // jusqu'au retour dans l'app (`IslandController.previewRunning`).
                    try? await Task.sleep(for: .milliseconds(600))
                    UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
                }
            }
            if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("Les activités en direct sont coupées pour Gluciprote", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else if previewStarted == false {
                Label("iOS a refusé d'afficher l'aperçu. Réessaie.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
            } else if previewStarted == true {
                Label("Aperçu lancé : l'app se ferme pour te le montrer.", systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.good)
            }
        } footer: {
            Text("L'aperçu s'affiche dans l'îlot et sur l'écran verrouillé ; quitte l'app pour le voir. Il s'arrête à ton retour dans l'app.")
        }
        // De retour dans l'app, l'aperçu est fermé : le message ne vaut plus.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { previewStarted = nil }
        }
    }

    @ViewBuilder
    private var settingsSections: some View {
        @Bindable var store = store
        Section {
            Toggle("Dynamic Island", isOn: $store.settings.islandEnabled)
                .disabled(inLoop)
                .onChange(of: store.settings.islandEnabled) { _, enabled in
                    Task {
                        if enabled {
                            // Notifications de l'îlot et lecture du pouls (Santé), puis premier affichage.
                            await monitor.requestAuthorization()
                            await health?.requestAuthorization()
                            await refresh()
                        } else {
                            await IslandController.shared.endAll()
                        }
                    }
                }
            if inLoop {
                Label("Loop est actif sur cet iPhone : l'îlot est affiché par Loop (Loop › Paramètres › Gestion des alertes › Activité en direct).", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline)
            } else if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("Les activités en direct sont coupées pour Gluciprote", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            // Sur l'iPhone de Loop, l'affichage se règle dans Loop : pas de mode ici.
            if !inLoop {
                Picker("Affichage", selection: $store.settings.islandMode) {
                    Text("Toujours").tag(IslandMode.always)
                    Text("Seulement aux événements").tag(IslandMode.eventsOnly)
                }
                .onChange(of: store.settings.islandMode) { Task { await refresh() } }
            }
        } footer: {
            Text("Sans Loop, iOS ne réveille l'app que toutes les 2 h environ : une mesure de plus de 15 min s'affiche en gris.")
        }

    }

    private static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    private func refresh() async {
        // Gluciprote seule sur l'iPhone de Loop : Loop relit aussitôt le réglage partagé et met son îlot à jour.
        // Dans Loop, le suivi des réglages s'en charge (`Glucoprot.observeIsland`).
        if Store.isStandaloneApp { IslandSync.notifyOtherApp() }
        // Réglage modifié : il s'applique aussitôt, même par-dessus un aperçu lancé.
        IslandController.shared.releasePreview()
        await IslandController.shared.refresh(store: store, isForeground: true)
        await IslandController.shared.scheduleMealReminders(store: store)
    }
}

/// Îlot replié dessiné en petit, avec des valeurs d'exemple (« 🩸 130 → | 💓 72 »).
struct MiniIsland: View {
    let layout: IslandLayout
    let tracksGlucose: Bool

    var body: some View {
        HStack(spacing: 0) {
            tile(layout.left)
            // Place de la caméra, au centre de l'îlot.
            Spacer(minLength: 34)
            tile(layout.right)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 12)
        .frame(width: 230, height: 32)
        .background(Color.black, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func tile(_ brick: IslandBrick) -> some View {
        let tile = IslandContent.sampleTile(brick, tracksGlucose: tracksGlucose)
        return HStack(spacing: 3) {
            MetricIcon(tile.icon)
            Text(tile.text)
                .foregroundStyle(color(tile.tint))
                .monospacedDigit()
            // « En alternance » : la brique montrée change toutes les 3 min 30.
            if brick == .rotation {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    /// Couleurs de l'îlot : vert de la plage cible (130 mg/dL), bleu du prochain repas, sinon blanc.
    private func color(_ tint: IslandTint) -> Color {
        switch tint {
        case .glucose: Color(UIColor(hex: 0x2FBF71))
        case .meal: Color(UIColor(hex: 0x64A8FF))
        case .plain: .white
        }
    }
}

/// « Ajouter un îlot » : une brique à gauche, une à droite, parmi celles de cet iPhone, avec un aperçu en direct.
struct AddIslandSheet: View {
    let tracksGlucose: Bool
    let add: (IslandLayout) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var left: IslandBrick
    @State private var right: IslandBrick

    init(tracksGlucose: Bool, add: @escaping (IslandLayout) -> Void) {
        self.tracksGlucose = tracksGlucose
        self.add = add
        _left = State(initialValue: tracksGlucose ? .glucose : .burned)
        _right = State(initialValue: tracksGlucose ? .pulse : .eaten)
    }

    private var bricks: [IslandBrick] { IslandBrick.allCases.filter { $0.isAvailable(tracksGlucose: tracksGlucose) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        MiniIsland(layout: IslandLayout(left, right), tracksGlucose: tracksGlucose)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    picker("À gauche", selection: $left)
                    picker("À droite", selection: $right)
                }
            }
            .themedList()
            .navigationTitle("Ajouter un îlot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        add(IslandLayout(left, right))
                        dismiss()
                    }
                }
            }
        }
        .fontDesign(.rounded)
        .tint(Theme.accent)
    }

    private func picker(_ title: String, selection: Binding<IslandBrick>) -> some View {
        Picker(title, selection: selection) {
            ForEach(bricks, id: \.self) { brick in
                Label {
                    Text(brick.label)
                } icon: {
                    MetricIcon(IslandContent.sampleTile(brick, tracksGlucose: tracksGlucose).icon)
                }
                .tag(brick)
            }
        }
        .pickerStyle(.navigationLink)
    }
}
