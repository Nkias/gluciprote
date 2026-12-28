import SwiftUI

/// Message d'alerte gardé à l'écran jusqu'à ce qu'on le ferme. Chaque alerte envoyée en notification (actions de la
/// boucle de Loop, prévision d'hypo ou d'hyper) s'affiche aussi en haut de l'écran Repas, dans Gluciprote seule
/// comme dans Loop : une notification vue sur la montre se retrouve à l'ouverture de l'app.
public struct InboxMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case hypo, hyper, loopAction, other
    }

    public var id: String
    public var date: Date
    public var kind: Kind
    public var title: String
    public var body: String
    /// Alerte qui sonne : affichée en couleur.
    public var urgent: Bool
    /// Même origine (une alerte de prévision, ou une action courante de Loop, par type). Avant la V106 le nouveau
    /// message remplaçait l'ancien ; depuis, tous restent : le groupe sert à écarter le doublon de l'autre app, à
    /// réunir un message et sa notification, et à tenir sur une ligne les simulations de la boucle qui se suivent.
    public var group: String?
    /// Le message porte le bouton « Ouvrir le Log » (V104). Absent des messages de la V103.
    public var opensInsulinLog: Bool?
    /// V106, tous absents des messages d'avant : demande qui attend une réponse (« À traiter »), notification
    /// retenue par la coupure des alertes (non sonnée), et notification d'origine (identifiant, date et texte, pour
    /// ne pas compter deux fois un événement). `captured` : la ligne vient d'une notification, sans message explicite.
    public var toHandle: Bool?
    public var silenced: Bool?
    var notificationID: String?
    var notificationDate: Date?
    var notificationText: String?
    var captured: Bool?

    public init(id: String = UUID().uuidString, date: Date = .now, kind: Kind, title: String, body: String,
                urgent: Bool, group: String? = nil, opensInsulinLog: Bool? = nil, toHandle: Bool? = nil,
                silenced: Bool? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.title = title
        self.body = body
        self.urgent = urgent
        self.group = group
        self.opensInsulinLog = opensInsulinLog
        self.toHandle = toHandle
        self.silenced = silenced
    }
}

/// Messages rangés dans l'App Group : l'alerte part souvent de Loop, et Gluciprote seule doit la montrer aussi.
/// La liste et ce que l'écran a noté (lu, masqué, traité) sont sous des clés distinctes : l'envoi (boucle, alertes)
/// n'écrit que la liste, l'écran que ses notes. Les deux apps ne réécrivent donc jamais la même liste pour deux
/// raisons différentes (le verrou ne protège qu'une app).
/// V106 : ce qui sort de la liste (4 jours, 60 lignes) est ajouté au journal (fichier), réponse et masquage compris.
public enum AlertInbox {
    static let listKey = "glucoprot.inbox.messages"
    /// Fermetures d'avant la V106, lues seulement.
    static let dismissedKey = "glucoprot.inbox.dismissed"
    static let readKey = "glucoprot.inbox.read"
    static let maskedKey = "glucoprot.inbox.masked"
    static let handledKey = "glucoprot.inbox.handled"
    /// Date du dernier message sorti de la liste : une notification plus ancienne encore affichée par iOS n'y revient pas.
    static let evictedBeforeKey = "glucoprot.inbox.evictedBefore"
    /// Alertes de prévision : les deux apps calculent les mêmes ; un message du même groupe arrivé depuis moins
    /// longtemps est un doublon de l'autre app, ignoré.
    public static let duplicateWindow: TimeInterval = 10 * 60
    /// Au-delà, un message non lu est ancien : la situation a pu changer depuis.
    static let staleAge: TimeInterval = 60 * 60
    /// Journal illisible ou plein : au-delà, les messages les plus anciens quittent quand même la liste.
    static let hardLimit = 2 * AlertMessages.rawLimit
    /// Écran à redessiner : nouveau message ou note de l'écran, dans cette app.
    public static let changed = Notification.Name("glucoprot.inbox.changed")

    /// Ouvre l'onglet Log de Loop (V104), branché par Loop ; nil (Gluciprote seule) : pas de bouton.
    @MainActor public static var openInsulinLog: (() -> Void)?

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppGroup.identifier) }
    static var archiveURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appendingPathComponent("glucoprot-messages-journal.jsonl")
    }
    /// Récursif : une écriture ne se bloque jamais elle-même. La liste est toujours écrite avant les autres clés,
    /// pour qu'un message arrivé pendant une écriture la relise complète.
    private static let lock = NSRecursiveLock()

    static func load(_ defaults: UserDefaults?) -> [InboxMessage] {
        decoded(defaults) ?? []
    }

    /// Nil si la liste enregistrée est illisible (version plus récente de l'app) : rien n'est alors réécrit.
    private static func decoded(_ defaults: UserDefaults?) -> [InboxMessage]? {
        guard let data = defaults?.data(forKey: listKey) else { return [] }
        return try? JSONDecoder().decode([InboxMessage].self, from: data)
    }

    static func flags(_ defaults: UserDefaults?) -> InboxFlags {
        InboxFlags(read: Set(defaults?.stringArray(forKey: readKey) ?? []),
                   masked: (defaults?.dictionary(forKey: maskedKey) as? [String: Date]) ?? [:],
                   handled: (defaults?.dictionary(forKey: handledKey) as? [String: Date]) ?? [:],
                   legacyClosed: Set(defaults?.stringArray(forKey: dismissedKey) ?? []))
    }

    // MARK: Écriture de la liste

    /// Nouveau message. Il remplace sa version précédente (même identifiant). Avec `duplicateWindow`, un message du
    /// même groupe arrivé depuis moins longtemps le rend inutile (doublon de l'autre app).
    public static func post(_ message: InboxMessage, duplicateWindow: TimeInterval? = nil) {
        post(message, duplicateWindow: duplicateWindow, defaults: defaults, archive: archiveURL, now: .now)
    }

    static func post(_ message: InboxMessage, duplicateWindow: TimeInterval? = nil, defaults: UserDefaults?,
                     archive: URL? = nil, now: Date? = nil) {
        let written: Bool = lock.withLock {
            guard let all = decoded(defaults) else { return false }
            var message = message
            if message.toHandle == nil, AlertMessages.asksAnswer(message) { message.toHandle = true }
            if let group = message.group, let duplicateWindow,
               all.contains(where: { $0.group == group && abs(message.date.timeIntervalSince($0.date)) < duplicateWindow }) {
                return false
            }
            let before = defaults?.object(forKey: evictedBeforeKey) as? Date
            if message.captured == true, let before, message.date <= before { return false }
            guard let merged = AlertMessages.merge(message, into: all) else { return false }
            let flags = flags(defaults)
            var (kept, evicted) = AlertMessages.retention(merged, flags: flags, now: now ?? message.date)
            if !evicted.isEmpty {
                let records = evicted.map {
                    ArchivedMessage(message: $0, maskedAt: flags.masked[$0.id], handledAt: flags.handled[$0.id])
                }
                if !append(records, to: archive) {
                    // Journal non écrit : rien n'est perdu, les messages restent dans la liste (jusqu'à `hardLimit`).
                    let overflow = max(0, merged.count - hardLimit)
                    kept = Array(merged.dropFirst(overflow))
                    evicted = Array(merged.prefix(overflow))
                }
            }
            guard let data = try? JSONEncoder().encode(kept) else { return false }
            defaults?.set(data, forKey: listKey)
            if let newest = evicted.map(\.date).max(), newest > (before ?? .distantPast) {
                defaults?.set(newest, forKey: evictedBeforeKey)
            }
            return true
        }
        if written { notifyChanged() }
    }

    /// Une ligne JSON par message, ajoutée en fin de fichier : rien n'y est jamais réécrit. Faux si l'écriture échoue.
    private static func append(_ records: [ArchivedMessage], to url: URL?) -> Bool {
        guard let url else { return false }
        var data = Data()
        for record in records {
            guard let line = try? JSONEncoder().encode(record) else { return false }
            data.append(line)
            data.append(0x0A)
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url)
            }
            return true
        } catch {
            return false
        }
    }

    /// Les écrans se redessinent sur le fil principal (la boucle de Loop écrit depuis sa propre file).
    private static func notifyChanged() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }

    // MARK: Lecture

    /// Nombre de messages non lus, celui de « Alerte à vérifier » et de Configuration (`AlertMessages.unreadCount`).
    public static var unreadCount: Int { unreadCount(defaults: defaults, now: .now) }

    static func unreadCount(defaults: UserDefaults?, now: Date) -> Int {
        AlertMessages.unreadCount(load(defaults), flags: flags(defaults), now: now)
    }

    /// Journal complet : ce qui est sorti de la liste puis la liste, masqués compris.
    static func journal(_ defaults: UserDefaults?, archive: URL?) -> [ArchivedMessage] {
        var records: [ArchivedMessage] = []
        if let archive, let data = try? Data(contentsOf: archive) {
            records = data.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(ArchivedMessage.self, from: Data($0)) }
        }
        let flags = flags(defaults)
        records += load(defaults).map {
            ArchivedMessage(message: $0, maskedAt: flags.masked[$0.id], handledAt: flags.handled[$0.id])
        }
        return records
    }

    static func journalCSV() -> String { AlertMessages.exportCSV(journal(defaults, archive: archiveURL)) }

    // MARK: Notes de l'écran

    /// Garde les notes des messages encore dans la liste (les autres sont au journal) et ajoute `added`.
    private static func dated(_ current: [String: Date], adding added: [String], at date: Date, known: Set<String>)
        -> [String: Date] {
        var notes = current.filter { known.contains($0.key) }
        for id in added where known.contains(id) && notes[id] == nil { notes[id] = date }
        return notes
    }

    /// L'ouverture de la page : lus, sauf les « À traiter ».
    static func markRead(_ ids: [String]) { markRead(ids, defaults: defaults) }

    static func markRead(_ ids: [String], defaults: UserDefaults?) {
        let written: Bool = lock.withLock {
            let messages = load(defaults)
            let flags = flags(defaults)
            let allowed = Set(messages.filter { !flags.isPending($0) }.map(\.id))
            let read = flags.read.union(ids.filter(allowed.contains))
            guard read != flags.read else { return false }
            // Notes de messages qui n'existent plus : oubliées.
            defaults?.set(read.intersection(messages.map(\.id)).sorted(), forKey: readKey)
            return true
        }
        if written { notifyChanged() }
    }

    /// « Supprimer » : le message est masqué avec sa date. Rien n'est effacé, aucune alerte n'est acquittée ni
    /// coupée, et un « À traiter » sans réponse reste.
    static func mask(_ ids: [String], at date: Date = .now) { mask(ids, at: date, defaults: defaults) }

    static func mask(_ ids: [String], at date: Date, defaults: UserDefaults?) {
        let written: Bool = lock.withLock {
            let messages = load(defaults)
            let flags = flags(defaults)
            let allowed = messages.filter { !flags.isPending($0) }.map(\.id).filter(ids.contains)
            let masked = dated(flags.masked, adding: allowed, at: date, known: Set(messages.map(\.id)))
            guard masked != flags.masked else { return false }
            defaults?.set(masked, forKey: maskedKey)
            return true
        }
        if written { notifyChanged() }
    }

    /// Réponse à un « À traiter » (« C'est vérifié », ou fiche d'écart de pompe qui n'attend plus) : le message
    /// rejoint la liste, avec la date de la réponse. Aucun traitement n'en dépend.
    static func markHandled(_ ids: [String], at date: Date = .now) { markHandled(ids, at: date, defaults: defaults) }

    static func markHandled(_ ids: [String], at date: Date, defaults: UserDefaults?) {
        let written: Bool = lock.withLock {
            let messages = load(defaults)
            let flags = flags(defaults)
            let pending = messages.filter { flags.isPending($0) }.map(\.id).filter(ids.contains)
            let handled = dated(flags.handled, adding: pending, at: date, known: Set(messages.map(\.id)))
            guard handled != flags.handled else { return false }
            defaults?.set(handled, forKey: handledKey)
            return true
        }
        if written { notifyChanged() }
    }

    /// Écarts de pompe : les demandes dont la fiche n'attend plus de réponse (journal de Loop) quittent « À traiter ».
    /// `awaiting` nil (Gluciprote seule, journal de Loop inconnu) : rien ne change.
    static func resolvePumpChecks(awaiting: Set<String>?) {
        resolvePumpChecks(awaiting: awaiting, defaults: defaults, now: .now)
    }

    static func resolvePumpChecks(awaiting: Set<String>?, defaults: UserDefaults?, now: Date) {
        guard let awaiting else { return }
        let done = AlertMessages.answeredPumpChecks(load(defaults), flags: flags(defaults), awaiting: awaiting, now: now)
        if !done.isEmpty { markHandled(done, at: now, defaults: defaults) }
    }
}

extension ForecastAlert {
    /// Message gardé à l'écran pour cette alerte de prévision.
    var inboxMessage: InboxMessage {
        let kind: InboxMessage.Kind
        switch self.kind {
        case .hypoNow, .hypo, .fastFall: kind = .hypo
        case .hyper, .fastRise, .aboveExpected, .pumpFailure: kind = .hyper
        case .restingHeartHigh, .lowNightOxygen, .heartEvent: kind = .other
        }
        return InboxMessage(kind: kind, title: title,
                            body: message + (causes.first.map { "\nCause possible : \($0)" } ?? ""),
                            urgent: isLow || self.kind == .pumpFailure, group: "forecast.\(self.kind.rawValue)")
    }
}

/// Tient à jour le nombre de messages non lus : à l'apparition de l'écran, au retour au premier plan, à chaque
/// message ou note dans cette app, et chaque minute (l'autre app, Loop ou Gluciprote seule, a pu en écrire un).
/// L'écran porte ce nombre : une ligne absente d'une liste ne pourrait pas se charger elle-même.
private struct AlertInboxUpdates: ViewModifier {
    @Binding var unread: Int
    let loop: GlucoprotLoopBridge?

    func body(content: Content) -> some View {
        content
            .onAppear(perform: reload)
            // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in reload() }
            .onReceive(NotificationCenter.default.publisher(for: AlertInbox.changed)) { _ in reload() }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    if UIApplication.shared.applicationState == .active { reload() }
                }
            }
    }

    private func reload() {
        AlertInbox.syncDelivered()
        AlertInbox.resolvePumpChecks(awaiting: loop?.awaitingPumpReviewIDs)
        let fresh = AlertInbox.unreadCount
        if fresh != unread { unread = fresh }
    }
}

extension View {
    func alertInboxUpdates(_ unread: Binding<Int>, loop: GlucoprotLoopBridge?) -> some View {
        modifier(AlertInboxUpdates(unread: unread, loop: loop))
    }
}
