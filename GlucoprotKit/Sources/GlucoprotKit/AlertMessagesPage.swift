import SwiftUI
import UniformTypeIdentifiers

// V106, page « Messages d'alerte » : tout au même endroit (décision de conception). De haut en bas :
// la vérification de la pompe puis les alertes en cours tant qu'elles durent (à la place et dans l'ordre qu'elles
// avaient en haut de la page « Alertes »), les autres demandes « À traiter » avec leurs boutons, puis tous les
// messages par jour, du plus récent au plus ancien. La page « Alertes » ne garde que les réglages.
// Rien ici n'envoie, ne coupe ni n'acquitte une alerte : la page lit, marque comme lu et masque.

/// Journal des messages, préparé seulement au moment du partage.
struct AlertJournalFile: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { _ in
            Data(("\u{FEFF}" + AlertInbox.journalCSV()).utf8)
        }
        .suggestedFileName("journal-des-messages.csv")
    }
}

struct AlertMessagesPage: View {
    let loop: GlucoprotLoopBridge?
    var focus: String? = nil
    var modal = false
    /// L'app est-elle au premier plan ? État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours
    /// le premier plan. Un message arrivé app en arrière-plan, page restée ouverte, n'est donc pas marqué lu.
    var isActive: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    @Environment(\.dismiss) private var dismiss
    @Environment(AlertMonitor.self) private var alertMonitor: AlertMonitor?
    /// Présent quand la page s'ouvre dans la Configuration ; absent depuis le menu ☰ ou une notification (relu
    /// alors dans `Glucoprot.shared`).
    @Environment(Store.self) private var environmentStore: Store?
    @State private var messages: [InboxMessage] = []
    @State private var flags = InboxFlags()
    /// Lus pendant cette visite : ils restent en couleur jusqu'à la sortie de la page.
    @State private var seenNow: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var detail: ForecastAlert?
    @State private var clock = Date.now
    @State private var visible = false

    private var store: Store? { environmentStore ?? Glucoprot.shared?.store }

    var body: some View {
        let active = (alertMonitor ?? Glucoprot.shared?.monitor)?.displayed(at: clock) ?? []
        // Un écart de pompe est montré par sa fiche (avec ses boutons) quand Loop est là : pas de seconde ligne.
        let requests = AlertMessages.pending(messages, flags: flags, now: clock)
            .filter { loop == nil || AlertMessages.pumpCheckEntry($0) == nil }
        let days = AlertMessages.days(AlertMessages.listed(messages, flags: flags, now: clock))
        List {
            // Écarts de pompe à traiter, avec leurs boutons, puis les alertes en cours tant qu'elles durent : les
            // deux gardent la tête de page, dans l'ordre qu'elles avaient dans « Alertes ».
            if let review = loop?.pumpReviewSection(focus: focus) { review }
            if !active.isEmpty {
                Section("Alertes en cours") {
                    ForEach(active) { alert in
                        Button { detail = alert } label: { AlertRow(alert: alert) }
                    }
                }
            }
            // Autres demandes à traiter.
            if let store { UnmatchedInsulinBanner().environment(store) }
            if !requests.isEmpty {
                Section {
                    ForEach(requests) { request in
                        AlertRequestRow(message: request, now: clock, opensLog: !modal)
                    }
                } header: {
                    Text("À traiter")
                } footer: {
                    Text("Une demande reste ici jusqu'à ta réponse, au plus 4 jours.")
                }
            }
            if let store {
                AlcoholBanner().environment(store)
                PenBasalBanner().environment(store)
            }
            // Messages, par jour.
            ForEach(days, id: \.day) { day in
                Section(Self.dayTitle(day.day, now: clock)) {
                    ForEach(day.groups) { group in
                        groupRow(group)
                            .swipeActions {
                                Button("Supprimer") { AlertInbox.mask(group.messages.map(\.id)) }
                                    .tint(.gray)
                            }
                    }
                }
            }
            Section {
                if days.isEmpty {
                    Text("Aucun message.").foregroundStyle(Theme.muted)
                }
                ShareLink(item: AlertJournalFile(), preview: SharePreview("Journal des messages")) {
                    Label("Exporter le journal des messages", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text("La liste garde 60 messages ou 4 jours, la première limite atteinte. Supprimer un message le masque seulement : le journal exporté le garde avec la date du masquage. Cela ne répond à aucune demande et ne coupe aucune alerte.")
            }
        }
        .themedList()
        .sheet(item: $detail) { alert in
            if let store { AlertDetailView(alert: alert).environment(store) }
        }
        .toolbar {
            if modal {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
            }
        }
        .navigationTitle("Messages d'alerte")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            visible = true
            AlertInbox.syncDelivered()
            reload()
        }
        .onDisappear { visible = false }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: AlertInbox.changed)) { _ in reload() }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in reload() }
    }

    /// Relit la liste ; page à l'écran et app au premier plan, ce qui s'affiche est lu, sauf les « À traiter ».
    private func reload() {
        clock = .now
        AlertInbox.resolvePumpChecks(awaiting: loop?.awaitingPumpReviewIDs)
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        messages = AlertInbox.load(defaults)
        flags = AlertInbox.flags(defaults)
        guard visible, isActive() else { return }
        let unread = AlertMessages.readableOnOpen(messages, flags: flags)
        if !unread.isEmpty {
            seenNow.formUnion(unread)
            AlertInbox.markRead(unread)
        }
    }

    @ViewBuilder
    private func groupRow(_ group: MessageGroup) -> some View {
        let grey = AlertMessages.isGrey(group, flags: flags, seenNow: seenNow)
        let background = AlertMessageRow.background(group.latest, grey: grey)
        if group.count == 1 {
            AlertMessageRow(message: group.latest, grey: grey, handledAt: flags.handled[group.latest.id], now: clock,
                            opensLog: !modal)
                .listRowBackground(background)
        } else {
            // Messages qui se suivent sur une ligne : le détail au toucher (les heures, et le texte de chacun quand
            // ils diffèrent).
            let uniform = group.isUniform
            DisclosureGroup(isExpanded: Binding(
                get: { expanded.contains(group.id) },
                set: { if $0 { expanded.insert(group.id) } else { expanded.remove(group.id) } })) {
                ForEach(group.messages) { message in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AlertMessages.exportDate(message.date))
                        if !uniform {
                            Text(message.title)
                            Text(message.body)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                }
            } label: {
                AlertMessageRow(message: group.latest, grey: grey, count: group.count, uniform: uniform, handledAt: nil,
                                now: clock, opensLog: !modal)
            }
            .listRowBackground(background)
        }
    }

    /// « 21:09 · il y a 25 min », « 17:02 · il y a 4 h », « 6 nov. 20:15 ».
    static func timeText(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        guard calendar.isDate(date, inSameDayAs: now) else {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        let age = minutes < 1 ? "à l'instant" : minutes < 60 ? "il y a \(minutes) min" : "il y a \(minutes / 60) h"
        return date.formatted(date: .omitted, time: .shortened) + " · " + age
    }

    static func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Aujourd'hui" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Hier"
        }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "fr_FR"))).capitalized
    }
}

/// Une ligne de la liste : en couleur tant qu'elle n'est pas lue, en gris ensuite.
struct AlertMessageRow: View {
    let message: InboxMessage
    let grey: Bool
    var count = 1
    /// Faux : la ligne réunit des messages de textes différents.
    var uniform = true
    let handledAt: Date?
    let now: Date
    let opensLog: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: Self.icon(message.kind))
                .font(.title3)
                .foregroundStyle(grey ? .gray : Self.color(message))
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.title(message, count: count, uniform: uniform))
                    .font(grey ? .subheadline : .subheadline.bold())
                    .foregroundStyle(grey ? .secondary : .primary)
                Text(message.body)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if opensLog, message.opensInsulinLog == true, let open = AlertInbox.openInsulinLog {
                    Button("Ouvrir le Log", action: open)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                Text(Self.caption(message, grey: grey, handledAt: handledAt, now: now))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    /// « Capteur (3 fois) » pour des messages identiques qui se suivent ; « … (et 11 autres avant) » quand leurs
    /// textes diffèrent (simulations de la boucle) : le titre montré est celui du plus récent.
    static func title(_ message: InboxMessage, count: Int, uniform: Bool = true) -> String {
        guard count > 1 else { return message.title }
        if uniform { return "\(message.title) (\(count) fois)" }
        return "\(message.title) (et \(count - 1) \(count == 2 ? "autre" : "autres") avant)"
    }

    /// Heure, puis l'état du message : non sonné (coupure ou mode « Essentielles »), traité, ancien s'il n'est pas lu.
    static func caption(_ message: InboxMessage, grey: Bool, handledAt: Date?, now: Date) -> String {
        var parts = [AlertMessagesPage.timeText(message.date, now: now)]
        if message.silenced == true { parts.append("non sonnée : alertes coupées ou mode Essentielles") }
        if let handledAt { parts.append("traité à " + handledAt.formatted(date: .omitted, time: .shortened)) }
        if !grey, now.timeIntervalSince(message.date) > AlertInbox.staleAge { parts.append("ancien, la situation a pu changer") }
        return parts.joined(separator: " · ")
    }

    static func background(_ message: InboxMessage, grey: Bool) -> Color {
        grey ? Color.gray.opacity(0.08) : color(message).opacity(message.urgent ? 0.22 : 0.10)
    }

    private static func icon(_ kind: InboxMessage.Kind) -> String {
        switch kind {
        case .hypo: return "arrow.down.circle.fill"
        case .hyper: return "arrow.up.circle.fill"
        case .loopAction: return "bolt.circle.fill"
        case .other: return "bell.circle.fill"
        }
    }

    private static func color(_ message: InboxMessage) -> Color {
        switch message.kind {
        case .hypo: return .red
        case .hyper: return .orange
        case .loopAction: return message.urgent ? .orange : .blue
        case .other: return .gray
        }
    }
}

/// Une demande de la zone « À traiter », avec ses boutons. « C'est vérifié » ne fait que ranger la demande dans la
/// liste : aucune dose, aucune alerte et aucun réglage n'en dépend.
struct AlertRequestRow: View {
    let message: InboxMessage
    let now: Date
    let opensLog: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message.title, systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.bold())
            Text(message.body)
                .font(.footnote)
            Text(AlertMessageRow.caption(message, grey: true, handledAt: nil, now: now))
                .font(.caption2)
                .foregroundStyle(.secondary)
            if AlertMessages.pumpCheckEntry(message) != nil {
                // Gluciprote seule : l'écart de pompe se traite dans Loop, avec Face ID.
                Text("La réponse se donne dans Loop.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                if opensLog, message.opensInsulinLog == true, let open = AlertInbox.openInsulinLog {
                    Button("Ouvrir le Log", action: open)
                }
                Button("C'est vérifié") { AlertInbox.markHandled([message.id]) }
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
        .listRowBackground(Color.orange.opacity(0.16))
    }
}

/// Configuration et menu ☰ : « Messages d'alerte », juste sous « Alertes », avec le nombre de non lus.
struct AlertMessagesSettingsLink: View {
    let loop: GlucoprotLoopBridge?
    @State private var unread = 0

    var body: some View {
        NavigationLink {
            AlertMessagesPage(loop: loop)
        } label: {
            SettingsRow(title: "Messages d'alerte", symbol: "tray.full", color: Theme.warning, soft: Theme.warningSoft,
                        value: Self.summary(unread))
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AlertInbox.changed)) { _ in refresh() }
    }

    static func summary(_ unread: Int) -> String {
        unread == 0 ? "" : unread == 1 ? "1 non lu" : "\(unread) non lus"
    }

    private func refresh() {
        unread = AlertInbox.unreadCount
    }
}
