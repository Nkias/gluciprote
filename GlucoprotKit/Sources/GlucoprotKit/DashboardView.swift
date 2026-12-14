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
    @State private var live = DashboardLive()
    @State private var periodDeliveries: [InsulinDelivery] = []
    @State private var weightActiveKcal: [Date: Double] = [:]
    @State private var enteringWeight = false

    /// Rafraîchissement des données de Loop.
    private static let refreshSeconds = 60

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
                .task(id: period) { await loadPeriodDeliveries() }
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
            DashboardFoodSections(period: period, now: live.now, weightActiveKcal: $weightActiveKcal, enteringWeight: $enteringWeight)
        }
    }

    @ViewBuilder
    private var loopComposition: some View {
        DashboardNowSection(live: live)
        DashboardForecastSection(live: live)
        DashboardSummarySection(period: period, deliveries: periodDeliveries, now: live.now)
        DashboardGoalsSection(period: period, now: live.now)
    }

    // MARK: Sélecteur

    private var periodPicker: some View {
        Picker("Période", selection: $period) {
            ForEach(DashboardPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: Chargement

    private func refreshLive() async {
        while !Task.isCancelled {
            let now = Date.now
            let iob = await loop?.insulinOnBoard()
            let deliveries = await loop?.insulinDeliveries(start: now.addingTimeInterval(-24 * 3600), end: now) ?? []
            live = DashboardLive(now: now, insulinOnBoard: iob, device: loop?.deviceSnapshot(now: now),
                                 recentDeliveries: deliveries)
            try? await Task.sleep(for: .seconds(Self.refreshSeconds))
        }
    }

    private func loadPeriodDeliveries() async {
        let now = Date.now
        let start = period.interval(now: now, calendar: .current).start
        periodDeliveries = await loop?.insulinDeliveries(start: start, end: now) ?? []
    }
}
