import Foundation

// V106, page « Messages d'alerte » : limites, regroupement, non lus, masquage, doublons et export. Logique pure, sans
// écran ni stockage. Rien ici n'envoie, ne coupe ni n'acquitte une alerte et aucune dose n'en dépend.

/// Ce que l'écran a noté sur les messages, rangé à part de la liste (voir `AlertInbox`), par identifiant de message.
struct InboxFlags: Equatable {
    var read: Set<String> = []
    /// Messages supprimés par l'utilisateur : masqués, avec la date du masquage.
    var masked: [String: Date] = [:]
    /// Demandes « À traiter » qui ont reçu leur réponse, avec la date de la réponse.
    var handled: [String: Date] = [:]
    /// Fermetures d'avant la V106 : elles valent lecture.
    var legacyClosed: Set<String> = []

    func isRead(_ message: InboxMessage) -> Bool { read.contains(message.id) || legacyClosed.contains(message.id) }
    /// Demande qui attend encore sa réponse.
    func isPending(_ message: InboxMessage) -> Bool { message.toHandle == true && handled[message.id] == nil }
    /// Un « À traiter » sans réponse n'est jamais masqué.
    func isMasked(_ message: InboxMessage) -> Bool { masked[message.id] != nil && !isPending(message) }
}

/// Une ligne de la liste : un message, ou des messages qui se suivent et tiennent sur une ligne (identiques, ou
/// simulations de la boucle), le plus récent en tête.
struct MessageGroup: Identifiable, Equatable {
    var messages: [InboxMessage]
    var latest: InboxMessage { messages[0] }
    var count: Int { messages.count }
    /// Faux si la ligne réunit des messages de textes différents (simulations de la boucle qui se suivent).
    var isUniform: Bool { messages.allSatisfy { AlertMessages.text($0) == AlertMessages.text(messages[0]) } }
    /// Le plus ancien : la ligne garde son état déplié quand un message identique s'ajoute.
    var id: String { messages[messages.count - 1].id }
}

/// Message gardé par le journal, avec la date de sa réponse et celle de son masquage s'il a été supprimé.
struct ArchivedMessage: Codable, Equatable {
    var message: InboxMessage
    var maskedAt: Date?
    var handledAt: Date?
}

enum MessageTapRoute: Equatable {
    /// La notification demandait un geste précis : son écran s'ouvre, pas la page.
    case precise
    case insulinLog
    case messages
}

enum AlertMessages {
    /// Lignes gardées dans la liste (des messages identiques qui se suivent comptent pour une).
    static let limit = 60
    static let lifetime: TimeInterval = 4 * 24 * 3600
    /// Messages gardés au plus, regroupés ou masqués compris : la liste reste petite à relire et à réécrire.
    static let rawLimit = 400
    /// En deçà, une notification et un message explicite de même texte sont le même événement, et une notification
    /// revue (envoyée, affichée, touchée) est la même notification.
    static let sameEventWindow: TimeInterval = 120
    /// Catégorie et préfixe de `PumpCheckCenter` (Loop, que GlucoprotKit n'importe pas).
    static let pumpAskCategory = "loopv4.pumpCheck.ask"
    static let pumpCheckPrefix = "loopv4.pumpCheck."
    /// Groupe que Loop donne à une action courante de la boucle, sans son, jusqu'à une par boucle (`GhostConnector`),
    /// et début du titre d'une action simulée (`LoopAction.title`, LoopV4Kit).
    static let loopActionGroupPrefix = "loop."
    static let simulationTitlePrefix = "Simulation · "

    // MARK: Texte

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func text(_ message: InboxMessage) -> String { trimmed(message.title) + "\n" + trimmed(message.body) }

    // MARK: Regroupement

    static func isHypo(_ message: InboxMessage) -> Bool {
        if message.kind == .hypo { return true }
        let ids = [message.id, message.notificationID ?? "", message.group ?? ""].joined(separator: " ").lowercased()
        if ["hypo", "fastfall", "island.low"].contains(where: { ids.contains($0) }) { return true }
        let text = folded(message.title + " " + message.body)
        return ["hypo", "glycemie basse", "resucr", "chute rapide", "baisse rapide"].contains { text.contains($0) }
    }

    /// Au moindre doute, c'est une dose : mieux vaut deux lignes qu'une dose cachée dans un groupe.
    static func isDose(_ message: InboxMessage) -> Bool {
        let text = folded(message.title + " " + message.body)
        if ["bolus", "dose", "insuline", "basale", "inject", "correction", "debit", "unite"].contains(where: { text.contains($0) }) {
            return true
        }
        return (message.title + " " + message.body).range(of: #"\d\s?U(?![\p{L}])"#, options: .regularExpression) != nil
    }

    static func isGroupable(_ message: InboxMessage) -> Bool { !isHypo(message) && !isDose(message) }

    /// Action courante de la boucle en simulation : rien n'a été envoyé à la pompe, ce n'est pas une dose. Il faut le
    /// groupe de la boucle et le titre « Simulation » ; un message qui parle d'hypoglycémie n'en est jamais une.
    static func isSimulation(_ message: InboxMessage) -> Bool {
        message.group?.hasPrefix(loopActionGroupPrefix) == true && message.title.hasPrefix(simulationTitlePrefix)
            && !isHypo(message)
    }

    /// Deux messages qui se suivent tiennent-ils sur une ligne ? Des messages identiques (jamais une hypoglycémie
    /// ni une dose), ou des simulations de la boucle : avant la V106 chacune remplaçait la précédente, elles restent
    /// maintenant toutes, sans chasser les vrais messages de la liste.
    static func joins(_ message: InboxMessage, _ last: InboxMessage) -> Bool {
        if isSimulation(message), isSimulation(last) { return true }
        return isGroupable(message) && isGroupable(last) && last.kind == message.kind && text(last) == text(message)
    }

    /// `messages` du plus récent au plus ancien. Jamais de groupe pour une hypoglycémie ni pour une dose.
    static func groups(_ messages: [InboxMessage]) -> [MessageGroup] {
        var groups: [MessageGroup] = []
        for message in messages {
            if let last = groups.last?.latest, joins(message, last) {
                groups[groups.count - 1].messages.append(message)
            } else {
                groups.append(MessageGroup(messages: [message]))
            }
        }
        return groups
    }

    // MARK: Limites

    private static func newestFirst(_ messages: [InboxMessage]) -> [InboxMessage] {
        messages.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
    }

    private static func oldestFirst(_ messages: [InboxMessage]) -> [InboxMessage] {
        messages.sorted { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
    }

    static func isExpired(_ message: InboxMessage, now: Date) -> Bool {
        now.timeIntervalSince(message.date) > lifetime
    }

    /// Ce qui reste dans la liste et ce qui passe au journal : plus de 4 jours, ou au-delà de 60 lignes (les plus
    /// anciennes d'abord). Un « À traiter » ne sort jamais par le nombre ; un message masqué ne compte pas.
    static func retention(_ all: [InboxMessage], flags: InboxFlags, now: Date)
        -> (kept: [InboxMessage], evicted: [InboxMessage]) {
        let fresh = newestFirst(all.filter { !isExpired($0, now: now) })
        let counted = fresh.filter { !flags.isPending($0) && !flags.isMasked($0) }
        var out = Set(groups(counted).dropFirst(limit).flatMap(\.messages).map(\.id))
        // Plafond brut, masqués compris.
        out.formUnion(fresh.filter { !flags.isPending($0) && !out.contains($0.id) }.dropFirst(rawLimit).map(\.id))
        let kept = fresh.filter { !out.contains($0.id) }
        let keptIDs = Set(kept.map(\.id))
        return (oldestFirst(kept), oldestFirst(all.filter { !keptIDs.contains($0.id) }))
    }

    /// La liste de la page : ni les masqués, ni les « À traiter » (affichés en haut).
    static func listed(_ all: [InboxMessage], flags: InboxFlags, now: Date) -> [MessageGroup] {
        let visible = newestFirst(all).filter { !isExpired($0, now: now) && !flags.isMasked($0) && !flags.isPending($0) }
        return Array(groups(visible).prefix(limit))
    }

    /// Zone « À traiter » : les demandes sans réponse de moins de 4 jours, la plus récente d'abord.
    static func pending(_ all: [InboxMessage], flags: InboxFlags, now: Date) -> [InboxMessage] {
        newestFirst(all).filter { flags.isPending($0) && !isExpired($0, now: now) }
    }

    // MARK: Non lus

    /// Nombre montré par « Alerte à vérifier » et par Configuration : les lignes de la liste qui ont un message non
    /// lu, et chaque « À traiter » (jamais lu par la seule ouverture de la page).
    static func unreadCount(_ all: [InboxMessage], flags: InboxFlags, now: Date) -> Int {
        listed(all, flags: flags, now: now).filter { group in group.messages.contains { !flags.isRead($0) } }.count
            + pending(all, flags: flags, now: now).count
    }

    /// Ce que l'ouverture de la page marque comme lu : tout, sauf les « À traiter ».
    static func readableOnOpen(_ all: [InboxMessage], flags: InboxFlags) -> [String] {
        all.filter { !flags.isRead($0) && !flags.isPending($0) }.map(\.id)
    }

    /// Ligne en gris : tous ses messages sont lus et aucun ne l'a été pendant la visite en cours (`seenNow`).
    static func isGrey(_ group: MessageGroup, flags: InboxFlags, seenNow: Set<String>) -> Bool {
        group.messages.allSatisfy { flags.isRead($0) && !seenNow.contains($0.id) }
    }

    static func days(_ groups: [MessageGroup], calendar: Calendar = .current) -> [(day: Date, groups: [MessageGroup])] {
        var days: [(day: Date, groups: [MessageGroup])] = []
        for group in groups {
            let day = calendar.startOfDay(for: group.latest.date)
            if days.last?.day == day {
                days[days.count - 1].groups.append(group)
            } else {
                days.append((day, [group]))
            }
        }
        return days
    }

    // MARK: À traiter

    /// Le message attend-il une réponse ? Un écart de pompe à corriger ou non (catégorie de sa notification), une
    /// dose ou un réglage « à vérifier », un message qui renvoie au journal de l'insuline.
    static func asksAnswer(_ message: InboxMessage, category: String = "") -> Bool {
        if category == pumpAskCategory || message.opensInsulinLog == true { return true }
        return folded(message.title).contains("a verifier")
    }

    /// Fiche d'écart de pompe (journal de Loop) à laquelle répond cette demande ; nil pour toute autre demande.
    static func pumpCheckEntry(_ message: InboxMessage) -> String? {
        guard message.toHandle == true, let identifier = message.notificationID,
              identifier.hasPrefix(pumpCheckPrefix) else { return nil }
        return String(identifier.dropFirst(pumpCheckPrefix.count))
    }

    /// Demandes d'écart de pompe dont la fiche n'attend plus de réponse (`awaiting` : fiches encore en attente).
    static func answeredPumpChecks(_ all: [InboxMessage], flags: InboxFlags, awaiting: Set<String>, now: Date) -> [String] {
        all.filter { message in
            guard flags.isPending(message), let entry = pumpCheckEntry(message) else { return false }
            // Une minute de marge : la demande peut venir d'arriver.
            return !awaiting.contains(entry) && now.timeIntervalSince(message.date) > 60
        }.map(\.id)
    }

    // MARK: Doublons

    /// Message tiré d'une notification de l'app. Son identifiant est unique : celui de la notification revient.
    static func captured(identifier: String, title: String, body: String, category: String, date: Date,
                         urgent: Bool, silenced: Bool) -> InboxMessage {
        let stamp = String(Int((date.timeIntervalSince1970 * 1000).rounded()))
        var message = InboxMessage(id: identifier + "@" + stamp, date: date, kind: .other, title: title, body: body,
                                   urgent: urgent, silenced: silenced ? true : nil)
        message.notificationID = identifier
        message.notificationDate = date
        message.notificationText = text(message)
        message.captured = true
        let name = identifier.lowercased()
        if isHypo(message) {
            message.kind = .hypo
        } else if ["hyper", "island.high", "fastrise", "aboveexpected"].contains(where: { name.contains($0) })
                    || folded(title + " " + body).contains("hyper") {
            message.kind = .hyper
        } else if identifier.hasPrefix("loopv4.") {
            message.kind = .loopAction
        }
        if asksAnswer(message, category: category) { message.toHandle = true }
        return message
    }

    private static func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < sameEventWindow }

    /// Même événement dit par deux textes : même titre, et un texte qui commence par l'autre (le message explicite
    /// ajoute parfois une phrase à celui de la notification).
    static func sameEventText(_ a: InboxMessage, _ b: InboxMessage) -> Bool {
        guard trimmed(a.title) == trimmed(b.title) else { return false }
        let x = trimmed(a.body), y = trimmed(b.body)
        if x == y { return true }
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x.hasPrefix(y) || y.hasPrefix(x)
    }

    /// Alerte de prévision (« forecast.hypo » et « glucoprot.hypo ») ou de l'îlot (« island.low » et
    /// « glucoprot.island.low ») : le message explicite et sa notification n'ont pas toujours le même texte.
    static func sameAlert(group: String?, notification: String?) -> Bool {
        guard let group, let notification, notification.hasPrefix("glucoprot.") else { return false }
        let name = String(notification.dropFirst("glucoprot.".count))
        return group == name || group == "forecast." + name
    }

    private static func isSameEvent(explicit: InboxMessage, notification: InboxMessage) -> Bool {
        explicit.id == notification.notificationID || sameEventText(explicit, notification)
            || sameAlert(group: explicit.group, notification: notification.notificationID)
    }

    /// `message` ajouté à la liste. Nil : il y est déjà, rien à écrire.
    /// Un message explicite remplace sa version précédente (même identifiant). Une notification et le message
    /// explicite du même événement ne font qu'une ligne : le message explicite est gardé (il porte le type et le
    /// bouton du Log) avec la notification d'origine. Deux envois distincts ne sont jamais réunis ici.
    static func merge(_ message: InboxMessage, into all: [InboxMessage]) -> [InboxMessage]? {
        var all = all
        if message.captured == true {
            // Déjà notée : même notification, même texte, à moins de deux minutes (envoyée, puis affichée ou touchée).
            if all.contains(where: { $0.notificationID == message.notificationID
                && $0.notificationText == message.notificationText
                && $0.notificationDate.map { near($0, message.date) } == true }) { return nil }
            if let index = all.lastIndex(where: { $0.captured != true && $0.notificationID == nil
                && near($0.date, message.date) && isSameEvent(explicit: $0, notification: message) }) {
                all[index].notificationID = message.notificationID
                all[index].notificationDate = message.notificationDate
                all[index].notificationText = message.notificationText
                if message.toHandle == true { all[index].toHandle = true }
                if message.silenced == true { all[index].silenced = true }
                return all
            }
            all.removeAll { $0.id == message.id }
            all.append(message)
        } else {
            var new = message
            if let index = all.lastIndex(where: { $0.captured == true && near($0.date, new.date)
                && isSameEvent(explicit: new, notification: $0) }) {
                new.notificationID = all[index].notificationID
                new.notificationDate = all[index].notificationDate
                new.notificationText = all[index].notificationText
                if all[index].toHandle == true { new.toHandle = true }
                if all[index].silenced == true { new.silenced = true }
                all.remove(at: index)
            } else if let old = all.first(where: { $0.id == new.id }), new.notificationID == nil {
                // Nouvelle version du même message : elle garde la notification déjà rattachée.
                new.notificationID = old.notificationID
                new.notificationDate = old.notificationDate
                new.notificationText = old.notificationText
                if old.silenced == true { new.silenced = true }
            }
            all.removeAll { $0.id == new.id }
            all.append(new)
        }
        return oldestFirst(all)
    }

    // MARK: Ouverture depuis une notification

    static func tapRoute(identifier: String, asksPreciseAction: Bool, in all: [InboxMessage]) -> MessageTapRoute {
        if asksPreciseAction { return .precise }
        let match = newestFirst(all).first { $0.id == identifier || $0.notificationID == identifier }
        return match?.opensInsulinLog == true ? .insulinLog : .messages
    }

    // MARK: Export

    static func exportDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "dd/MM/yyyy HH:mm:ss"
        return formatter.string(from: date)
    }

    static func kindLabel(_ kind: InboxMessage.Kind) -> String {
        switch kind {
        case .hypo: return "Hypoglycémie"
        case .hyper: return "Hyperglycémie"
        case .loopAction: return "Action de la boucle"
        case .other: return "Autre"
        }
    }

    static let exportHeader = ["Date", "Type", "Titre", "Texte", "Urgent", "Coupée (non sonnée)", "À traiter", "Traité le",
                               "Masqué le", "Identifiant", "Notification d'origine"]

    /// Journal des messages en CSV (séparateur point-virgule), du plus ancien au plus récent. Un message masqué y
    /// reste, avec la date du masquage ; l'identifiant et la notification d'origine donnent la provenance.
    static func exportCSV(_ records: [ArchivedMessage]) -> String {
        func cell(_ text: String) -> String {
            // Un tableur ne doit jamais lire un texte comme une formule.
            let safe = text.first.map { "=+-@".contains($0) } == true ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        func flag(_ value: Bool?) -> String { value == true ? "oui" : "non" }
        let ordered = records.sorted {
            $0.message.date != $1.message.date ? $0.message.date < $1.message.date : $0.message.id < $1.message.id
        }
        let lines = ordered.map { record in
            let message = record.message
            return [exportDate(message.date), kindLabel(message.kind), message.title, message.body, flag(message.urgent),
                    flag(message.silenced), flag(message.toHandle), record.handledAt.map(exportDate) ?? "",
                    record.maskedAt.map(exportDate) ?? "", message.id, message.notificationID ?? ""]
                .map(cell).joined(separator: ";")
        }
        return ([exportHeader.joined(separator: ";")] + lines).joined(separator: "\n") + "\n"
    }
}
