import SwiftUI

enum AlertReviewIndex {
    static func distinct(_ messages: [InboxMessage], active: [ForecastAlert]) -> [InboxMessage] {
        let groups = Set(active.map { "forecast." + $0.kind.rawValue })
        return messages.filter { message in
            guard let group = message.group else { return true }
            return !groups.contains(group)
        }
    }
}

struct AlertReviewLink: View {
    let messages: [InboxMessage]
    let loop: GlucoprotLoopBridge?
    @Environment(AlertMonitor.self) private var monitor
    @Environment(\.scenePhase) private var phase
    @State private var date = Date.now
    let pending: Int

    var body: some View {
        let active = monitor.displayed(at: date)
        let count = active.count + pending + AlertReviewIndex.distinct(messages, active: active).count
        Group {
            if count > 0 {
                NavigationLink {
                    AlertsSettingsPage(loop: loop)
                } label: {
                    Label("Alerte à vérifier", systemImage: "bell.badge")
                        .foregroundStyle(Theme.danger)
                }
                .badge(count)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: phase) { _, value in if value == .active { refresh() } }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private func refresh() {
        date = .now
    }
}
