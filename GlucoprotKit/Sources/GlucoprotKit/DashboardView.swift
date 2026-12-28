// Dashboard avec Loop : sélecteur de période en haut, puis En ce moment, prévisions, Bilan et Objectifs.
// Lecture seule : rien n'est envoyé à la pompe depuis cet écran.
import SwiftUI

/// Données lues dans Loop, relues toutes les minutes. Une donnée absente reste nil (affichée « — »).
struct DashboardLive {
    var now = Date.now
    var insulinOnBoard: Double?
    var device: LoopDeviceSnapshot?
    /// Doses des dernières 24 h, pour la dernière injection et les bolus du graphe 1.
    var recentDeliveries: [InsulinDelivery] = []
}

struct DashboardView: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @AppStorage("glucoprot.dashboard.period") private var period = DashboardPeriod.day
    /// Nombre de périodes dont on a reculé (0 = période en cours), remis à 0 quand on change de période.
    @State private var periodOffset = 0
    @State private var live = DashboardLive()
    @State private var periodDeliveries: [InsulinDelivery] = []
    @State private var weightActiveKcal: [Date: Double] = [:]
    @State private var enteringWeight = false

    /// Rafraîchissement des données de Loop.
    private static let refreshSeconds = 60

    private var window: DashboardPeriodWindow { DashboardPeriodWindow(period: period, offset: periodOffset) }
    /// « Maintenant » des sections qui suivent la période : `live.now`, ou la fin de la période passée affichée.
    private var periodNow: Date { window.anchor(now: live.now, calendar: .current) }

    var body: some View {
        NavigationStack {
            List { composition }
                .themedList()
                .safeAreaInset(edge: .top, spacing: 0) { periodPicker }
                .navigationTitle("Dashboard")
                .navigationBarTitleDisplayMode(.inline)
                .menuButton()
                .sheet(isPresented: $enteringWeight) { WeightEntrySheet(activeKcal: weightActiveKcal) }
                .task { await refreshLive() }
                .task(id: window) { await loadPeriodDeliveries() }
                .onChange(of: period) { periodOffset = 0 }
        }
    }

    // MARK: Composition selon le mode

    /// Même règle que `showsLoop` : suivi du diabète actif ou vraie pompe pilotée par Loop. Sinon, composition
    /// de Gluciprote seule (`DashboardFoodSections`).
    private var showsLoop: Bool { store.settings.tracksGlucose || loop?.pilotsRealPump == true }

    @ViewBuilder
    private var composition: some View {
        if showsLoop {
            loopComposition
        } else {
            DashboardFoodSections(period: period, now: periodNow, weightActiveKcal: $weightActiveKcal, enteringWeight: $enteringWeight)
        }
    }

    @ViewBuilder
    private var loopComposition: some View {
        DashboardNowSection(live: live)
        // V106 lotDF
        DashboardCoverageSection(live: live)
        DashboardForecastSection(live: live)
        DashboardSummarySection(period: period, deliveries: periodDeliveries, now: periodNow)
        DashboardGoalsSection(period: period, now: periodNow)
    }

    // MARK: Sélecteur

    private var periodPicker: some View {
        VStack(spacing: 6) {
            Picker("Période", selection: $period) {
                ForEach(DashboardPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            periodNavigator
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// Flèche gauche : période précédente ; flèche droite : vers aujourd'hui (inactive sur la période en cours).
    private var periodNavigator: some View {
        HStack {
            Button { periodOffset = window.goingBack().offset } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 32)
            }
            .accessibilityLabel("Période précédente")
            Spacer()
            Text(window.title(now: live.now, calendar: .current))
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button { periodOffset = window.goingForward().offset } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 32)
            }
            .disabled(!window.canGoForward)
            .accessibilityLabel("Période suivante")
        }
    }

    // MARK: Chargement

    private func refreshLive() async {
        while !Task.isCancelled {
            let now = Date.now
            let iob = await loop?.insulinOnBoard()
            // La fenêtre d’historique du tableau de bord couvre les 24 dernières heures.
            let historyStart = now.addingTimeInterval(-24 * 3600)
            let deliveries = await loop?.insulinDeliveries(start: historyStart, end: now) ?? []
            live = DashboardLive(now: now, insulinOnBoard: iob, device: loop?.deviceSnapshot(now: now),
                                 recentDeliveries: deliveries)
            try? await Task.sleep(for: .seconds(Self.refreshSeconds))
        }
    }

    private func loadPeriodDeliveries() async {
        let interval = window.interval(now: Date.now, calendar: .current)
        periodDeliveries = await loop?.insulinDeliveries(start: interval.start, end: interval.end) ?? []
    }
}
