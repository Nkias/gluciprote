import SwiftUI

enum AlertReviewIndex {
    /// La ligne « Alerte à vérifier » se montre dès qu'il y a quelque chose à voir dans « Messages d'alerte » : une
    /// alerte en cours, une demande ou un bandeau qui attend, un message non lu. Sinon rien.
    static func isVisible(active: Int, toHandle: Int, unread: Int) -> Bool {
        active + toHandle + unread > 0
    }
}

/// Écran Principal : ouvre « Messages d'alerte », avec le nombre de messages non lus.
struct AlertReviewLink: View {
    /// Nombre de messages non lus (`AlertInbox.unreadCount`), tenu à jour par l'écran.
    let unread: Int
    let loop: GlucoprotLoopBridge?
    @Environment(AlertMonitor.self) private var monitor
    @Environment(Store.self) private var store: Store?
    @Environment(\.scenePhase) private var phase
    @State private var date = Date.now
    /// Écarts de pompe qui attendent une réponse.
    let pending: Int

    var body: some View {
        Group {
            if AlertReviewIndex.isVisible(active: monitor.displayed(at: date).count, toHandle: pending + banners, unread: unread) {
                NavigationLink {
                    AlertMessagesPage(loop: loop)
                } label: {
                    Label("Alerte à vérifier", systemImage: "bell.badge")
                        .foregroundStyle(Theme.danger)
                }
                .badge(unread)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: phase) { _, value in if value == .active { refresh() } }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    /// Ce que montraient les bandeaux de l'écran Principal avant la V106 (insuline sans repas, alcool, basale au
    /// stylo), passés dans « Messages d'alerte » : la ligne reste tant que l'un d'eux a quelque chose à montrer.
    private var banners: Int {
        guard let store else { return 0 }
        let unmatched = UnmatchedInsulin.watched(
            deletedMeals: LoopMealLog.deletedMealsByID, meals: store.meals, acknowledged: UnmatchedInsulin.acknowledged,
            now: date, insulinDuration: store.settings.longestInsulinActiveDuration).count
        let dismissed = UserDefaults(suiteName: AppGroup.identifier)?.double(forKey: "alcohol.dismissedDrink") ?? 0
        let alcohol = AlcoholReminder.bannerDrink(
            meals: store.meals, now: date,
            dismissed: dismissed > 0 ? Date(timeIntervalSinceReferenceDate: dismissed) : nil) == nil ? 0 : 1
        let pen = store.penBasals.contains { $0.isActive(at: date) } ? 1 : 0
        return unmatched + alcohol + pen
    }

    private func refresh() {
        date = .now
    }
}
