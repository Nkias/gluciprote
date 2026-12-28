import Charts
import SwiftUI

/// Courbes de suivi : calories mangées puis dépensées (jour, 7 jours, mois), protéines (mois, année), glycémie
/// et insuline (24 h, 7 jours, mois), cholestérol (bilans, graisses saturées et fibres), cœur (avec une montre), puis poids.
struct TrendsView: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @Environment(\.loopBridge) private var loop
    @State private var enteringWeight = false
    /// Sauvegarde ouverte depuis le bandeau d'export en retard (V104).
    @State private var openingExport = false
    /// Énergie active de Santé par jour, lue par la carte Poids et notée avec la pesée.
    @State private var weightActiveKcal: [Date: Double] = [:]

    @AppStorage(AppModule.overlayReview.key) private var overlayReviewConnected = true

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                // 7 jours sans pesée : rappel tout en haut.
                WeightReminderBanner(entering: $enteringWeight)
                ExportReminderBanner(opening: $openingExport)
                // Module « Export et présentation du Suivi » : sa ligne, et plus bas `trendExportHost()`.
                TrendsPresentationRow()
                CaloriesTrend()
                BurnedTrend()
                ProteinTrend()
                if store.settings.tracksGlucose {
                    GlucoseTrend()
                    // Module « Vue superposée » : son seul point de branchement.
                    if overlayReviewConnected {
                        OverlayReviewSections()
                    }
                }
                if store.settings.tracksCholesterol {
                    CholesterolTrend()
                }
                // Sommeil (myAir) : dès qu'une nuit est gardée.
                if !store.sleepNights.isEmpty {
                    SleepTrend()
                        .id("sommeil")
                }
                // Avant-dernier : le cœur, seulement avec une montre.
                HeartTrend()
                // Tout en bas : le poids.
                WeightTrendCard(activeKcal: $weightActiveKcal, entering: $enteringWeight)
            }
            .themedList()
            .trendExportHost()
            #if DEBUG
            // Capture `-GluciproteExport presentation` (simulateur) : ouvre directement la présentation.
            .navigationDestination(isPresented: .constant(UserDefaults.standard.string(forKey: "GluciproteExport") == "presentation")) {
                TrendsPresentationView()
            }
            #endif
            #if DEBUG
            // Capture `-GluciproteCaptures sommeil` : défile jusqu'à la carte Sommeil.
            .task {
                guard PrepareCaptures.screen == "sommeil" else { return }
                try? await Task.sleep(for: .seconds(2))
                proxy.scrollTo("sommeil", anchor: .top)
            }
            #endif
            }
            .sheet(isPresented: $enteringWeight) { WeightEntrySheet(activeKcal: weightActiveKcal) }
            .navigationDestination(isPresented: $openingExport) { BackupPage(startExport: true) }
            .navigationTitle("Suivi")
            .menuButton()
            .refreshable {
                if let loop {
                    let since = Calendar.current.date(byAdding: .day, value: -2, to: .now) ?? .now
                    let samples = await loop.glucoseSamples(since: since)
                    store.mergeSensorReadings(samples.map { GlucoseReading(date: $0.date, mgdl: $0.mgdl, source: .loop) })
                }
                await libre.sync(into: store, force: true)
                await MyAirService.shared.sync(into: store, force: true)
            }
        }
    }
}

/// Période affichée et navigation (‹ ›) d'un graphique.
struct PeriodNavigator<Period: Hashable & CaseIterable & Identifiable>: View where Period.AllCases: RandomAccessCollection {
    @Binding var period: Period
    let label: (Period) -> String
    let title: String
    let canGoForward: Bool
    let move: (Int) -> Void

    var body: some View {
        Picker("Période", selection: $period) {
            ForEach(Period.allCases) { Text(label($0)).tag($0) }
        }
        .pickerStyle(.segmented)

        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
            Spacer()
            Text(title).font(.headline)
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .disabled(!canGoForward)
        }
        .buttonStyle(.borderless)
    }
}
