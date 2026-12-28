import Foundation

// V106 (lot Q) : seul chemin qui modifie les réglages en service du moteur (`algorithm-settings.json`) :
// décision sur une proposition en liste d'attente, retour arrière demandé, retour arrière automatique.
// Le bilan quotidien n'écrit plus aucun réglage : il alimente la liste d'attente (`GhostDebriefService.record`).
// Rien ici ne peut envoyer d'insuline.

/// Changement appliqué sur décision, avec l'ancienne valeur et sa surveillance de 7 jours.
public struct AppliedSettingChange: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case watching, kept, notEvaluable, rolledBack
        /// Un déclencheur a sonné, mais la valeur précédente donnerait plus d'insuline : rien n'a été rétabli.
        case heldCautious
    }

    /// Identifiant de l'entrée correspondante dans l'historique des réglages.
    public var id: UUID
    public var date: Date
    public var parameter: String
    /// Ancienne valeur, gardée pour le retour arrière.
    public var from: Double
    public var to: Double
    public var reason: String
    /// Version des réglages juste avant le changement.
    public var fromVersion: Int
    /// Médiane du temps dans la cible des 4 semaines précédentes ; nil : trop peu de mesures.
    public var baselineTIR: Double?
    public var status: Status
    public var endedAt: Date?
    /// Pourquoi la surveillance a pris fin avant terme (déclencheur, retour demandé).
    public var endReason: String?
    /// Proposition de la liste d'attente à l'origine du changement ; nil : retour arrière demandé.
    public var proposalID: UUID?
}

/// Message à afficher après une surveillance (`AlertInbox` côté app).
public struct SettingsNotice: Equatable, Sendable {
    public var id: String
    public var date: Date
    public var title: String
    public var body: String
    public var urgent: Bool
}

/// Textes prêts à afficher pour l'écran « Réglages figés et propositions ».
public struct SettingsOverview: Equatable, Sendable {
    public struct Setting: Equatable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var value: String
        /// Dernier changement ; nil : valeur d'origine jamais modifiée.
        public var changed: Date?
    }

    public struct Proposal: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var date: Date
        public var label: String
        public var from: String
        public var to: String
        public var reason: String
        /// Effet sur l'insuline et résultat du rejeu.
        public var note: String
        /// Texte de la confirmation demandée avant d'appliquer.
        public var confirmText: String
    }

    public struct Entry: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var date: Date
        public var text: String
        public var status: String
        public var canRollBack: Bool
        /// Ce que le retour arrière demandé fera (texte de la confirmation).
        public var rollbackText: String
    }

    public var settings: [Setting]
    public var proposals: [Proposal]
    public var history: [Entry]
    /// Prochain changement possible ; nil : maintenant.
    public var nextAllowed: Date?
    public var unavailable: String?
}

public final class SettingsChangeCenter: @unchecked Sendable {
    public static let shared = SettingsChangeCenter()

    public struct Outcome: Equatable, Sendable {
        public var refusal: SettingsChangePolicy.Refusal?
        public var message: String
    }

    struct Queue: Codable {
        var proposals: [SettingProposal] = []
        var changes: [AppliedSettingChange] = []
    }

    /// Mesures gardées pendant la surveillance : Loop n'en garde que peu de jours.
    struct Watch: Codable {
        var changeID: UUID
        var samples: [GlucosePoint]
    }

    static let maxProposals = 100
    /// La surveillance tourne au plus une fois par minute.
    static let watchInterval: TimeInterval = 60
    /// Glycémies relues à chaque surveillance ; les plus anciennes sont déjà dans le fichier de surveillance.
    static let readBack: TimeInterval = 86400
    /// Un seul verrou pour toutes les instances : le bilan, l'écran et la surveillance écrivent les mêmes fichiers.
    private static let lock = NSLock()

    public let pilot: AlgorithmSettingsStore
    private let queueURL: URL
    private let watchURL: URL
    /// Dernière surveillance demandée (sous verrou).
    private var lastWatch: Date?

    public init(directory: URL? = nil) {
        let dir = directory ?? GhostJournal.journalURL.deletingLastPathComponent()
        pilot = AlgorithmSettingsStore(fileURL: dir.appendingPathComponent("algorithm-settings.json"))
        queueURL = dir.appendingPathComponent("settings-queue.json")
        watchURL = dir.appendingPathComponent("settings-watch.json")
    }

    // MARK: Lecture

    /// Toutes les propositions gardées, de la plus ancienne à la plus récente.
    public var proposals: [SettingProposal] { Self.lock.withLock { read().proposals } }

    public var pending: [SettingProposal] { proposals.filter { $0.status == .pending } }

    public var changes: [AppliedSettingChange] { Self.lock.withLock { read().changes } }

    public var isWatching: Bool { changes.contains { $0.status == .watching } }

    public func overview(now: Date = Date()) -> SettingsOverview {
        Self.lock.withLock {
            let queue = read()
            let current = pilot.current
            let history = pilot.history.filter(\.accepted)
            let watched = queue.changes.first { $0.status == .watching }
            let next = SettingsChangePolicy.nextAllowed(changes: changeDates(queue), now: now)
            let free = next == nil && watched == nil
            let restorable = restorableIDs(history, current: current, watched: watched?.id)
            let settings = AlgorithmSettings.parameterNames.map { name in
                SettingsOverview.Setting(
                    id: name, label: SettingsText.label(name), value: SettingsText.value(name, current.value(of: name)),
                    changed: history.last { $0.changes.contains { $0.parameter == name } }?.date)
            }
            let proposals = queue.proposals.filter { $0.status == .pending }.map { p -> SettingsOverview.Proposal in
                let label = SettingsText.label(p.parameter)
                let from = SettingsText.value(p.parameter, p.from), to = SettingsText.value(p.parameter, p.to)
                let effect = Self.insulinNote(p.parameter, from: p.from, to: p.to)
                return SettingsOverview.Proposal(
                    id: p.id, date: p.date, label: label, from: from, to: to, reason: p.reason,
                    note: effect + (p.replayNote.isEmpty ? "" : " " + Self.capitalized(p.replayNote) + "."),
                    confirmText: "\(label) : \(from) → \(to). \(effect) Le moteur utilisera cette valeur dès la prochaine "
                        + "boucle. Pendant 7 jours, une hypoglycémie ou une forte baisse du temps dans la cible annulera ce "
                        + "changement automatiquement, sauf si ce retour devait augmenter l'insuline après une "
                        + "hypoglycémie. Aucun autre réglage ne pourra changer pendant cette semaine.")
            }
            let entries = history.reversed().map { record -> SettingsOverview.Entry in
                let isWatched = record.id == watched?.id
                let canRollBack = restorable.contains(record.id) && (isWatched || free)
                return SettingsOverview.Entry(
                    id: record.id, date: record.date,
                    text: record.changes.map {
                        "\(SettingsText.label($0.parameter)) : \(SettingsText.value($0.parameter, $0.from)) → "
                            + SettingsText.value($0.parameter, $0.to)
                    }.joined(separator: "\n"),
                    status: Self.status(record, change: queue.changes.first { $0.id == record.id }),
                    canRollBack: canRollBack,
                    rollbackText: !canRollBack ? "" : record.changes.map {
                        "\(SettingsText.label($0.parameter)) reviendra à \(SettingsText.value($0.parameter, $0.from)). "
                            + Self.insulinNote($0.parameter, from: $0.to, to: $0.from)
                    }.joined(separator: " ")
                        + (isWatched ? " La surveillance de ce changement prendra fin."
                           : " Ce retour compte comme le changement de la semaine : il sera surveillé pendant 7 jours."))
            }
            return SettingsOverview(
                settings: settings, proposals: proposals, history: entries, nextAllowed: next,
                unavailable: pilot.isReadable ? nil
                    : "Le fichier des réglages est illisible. Les valeurs affichées sont celles d'origine et aucun "
                        + "changement n'est possible.")
        }
    }

    // MARK: Liste d'attente

    /// Une proposition en attente par réglage : la plus récente prend la place de l'ancienne, qui reste dans le
    /// fichier, marquée remplacée.
    public func enqueue(_ proposal: SettingProposal) {
        Self.lock.withLock {
            var queue = read()
            for i in queue.proposals.indices
            where queue.proposals[i].status == .pending && queue.proposals[i].parameter == proposal.parameter {
                queue.proposals[i].status = .replaced
            }
            queue.proposals.append(proposal)
            // Au-delà de la limite, les plus anciennes propositions déjà traitées sortent d'abord.
            while queue.proposals.count > Self.maxProposals {
                queue.proposals.remove(at: queue.proposals.firstIndex { $0.status != .pending } ?? 0)
            }
            write(queue)
        }
    }

    /// Bouton « Écarter » : la proposition reste dans le fichier, marquée écartée.
    public func dismiss(_ id: UUID) {
        Self.lock.withLock {
            var queue = read()
            guard let i = queue.proposals.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
            queue.proposals[i].status = .dismissed
            write(queue)
        }
    }

    // MARK: Décision

    /// Bouton « Appliquer », après confirmation. `history` : glycémies des 4 semaines précédentes (comparaison
    /// du septième jour).
    public func apply(_ id: UUID, history: [GlucosePoint], now: Date = Date()) -> Outcome {
        Self.lock.withLock {
            let queue = read()
            guard let i = queue.proposals.firstIndex(where: { $0.id == id && $0.status == .pending }) else {
                return refused(.obsolete)
            }
            return start(queue.proposals[i], proposalIndex: i, origin: .claude, verdict: "appliquée sur décision",
                         done: "Réglage appliqué.", history: history, now: now, queue: queue)
        }
    }

    /// Retour arrière demandé, après confirmation : le réglage de cette entrée reprend sa valeur précédente.
    /// Pour le changement en surveillance, le retour est immédiat et met fin à la surveillance. Pour une entrée
    /// plus ancienne, c'est le changement de la semaine : même limite, même surveillance.
    public func rollbackManually(_ entryID: UUID, history: [GlucosePoint] = [], now: Date = Date()) -> Outcome {
        Self.lock.withLock {
            guard pilot.isReadable else { return refused(.unreadable) }
            let records = pilot.history.filter(\.accepted)
            var queue = read()
            let watched = queue.changes.firstIndex { $0.status == .watching }
            guard restorableIDs(records, current: pilot.current, watched: watched.map { queue.changes[$0].id })
                    .contains(entryID),
                  let change = records.first(where: { $0.id == entryID })?.changes.first else { return refused(.obsolete) }
            if let i = watched, queue.changes[i].id == entryID {
                guard restore(change.parameter, from: change.to, to: change.from, fromVersion: queue.changes[i].fromVersion,
                              verdict: "retour arrière demandé", now: now) else { return refused(.unreadable) }
                queue.changes[i].status = .rolledBack
                queue.changes[i].endedAt = now
                queue.changes[i].endReason = "Retour arrière demandé."
                write(queue)
                return Outcome(refusal: nil, message: "Valeur précédente rétablie. La surveillance de ce changement est terminée.")
            }
            let back = SettingProposal(date: now, parameter: change.parameter, from: change.to, to: change.from,
                                       reason: "Retour arrière demandé")
            return start(back, proposalIndex: nil, origin: .rollback, verdict: "retour arrière demandé",
                         done: "Valeur précédente rétablie. Ce retour compte comme le changement de la semaine.",
                         history: history, now: now, queue: queue)
        }
    }

    // MARK: Surveillance

    /// À chaque nouvelle glycémie : début de la lecture des glycémies à donner à `observe`. nil : rien à surveiller
    /// ou surveillance déjà demandée depuis moins d'une minute.
    public func watchStart(now: Date = Date()) -> Date? {
        Self.lock.withLock {
            if let last = lastWatch, now >= last, now.timeIntervalSince(last) < Self.watchInterval { return nil }
            lastWatch = now
            guard let change = read().changes.first(where: { $0.status == .watching }) else { return nil }
            return max(change.date, now.addingTimeInterval(-Self.readBack))
        }
    }

    /// Juge le changement en surveillance avec les nouvelles mesures : retour arrière si un déclencheur est atteint.
    /// Rend le message à afficher.
    public func observe(_ samples: [GlucosePoint], now: Date = Date()) -> SettingsNotice? {
        Self.lock.withLock {
            var queue = read()
            guard let i = queue.changes.firstIndex(where: { $0.status == .watching }) else { return nil }
            var change = queue.changes[i]
            // Réglages illisibles : rien ne peut être rétabli, la surveillance attend.
            guard pilot.isReadable else { return nil }
            guard pilot.history.contains(where: { $0.id == change.id && $0.accepted }) else {
                // Arrêt de l'app entre l'écriture de la surveillance et celle du réglage : le changement n'a jamais
                // eu lieu. La proposition redevient en attente et la semaine n'est pas prise.
                queue.changes.remove(at: i)
                if let p = queue.proposals.firstIndex(where: { $0.id == change.proposalID && $0.status == .applied }) {
                    queue.proposals[p].status = .pending
                }
                write(queue)
                return nil
            }
            // Le réglage n'a plus la valeur du changement (fichier remplacé, retour déjà fait) : fin sans message.
            if let value = pilot.current.value(of: change.parameter), abs(value - change.to) > 1e-9 {
                change.status = .rolledBack
                change.endedAt = now
                change.endReason = "La valeur en service n'était plus celle du changement."
                queue.changes[i] = change
                write(queue)
                return nil
            }
            let watched = record(samples, for: change)
            let verdict = SettingsRollbackPolicy.evaluate(changeDate: change.date, samples: watched,
                                                          baselineTIR: change.baselineTIR, now: now)
            let label = SettingsText.label(change.parameter)
            let previous = SettingsText.value(change.parameter, change.from)
            let changed = SettingsText.value(change.parameter, change.to)
            let id = "loopv4.settings." + change.id.uuidString
            var notice: SettingsNotice?
            switch verdict {
            case .watching:
                return nil
            case .kept:
                change.status = .kept
            case .notEvaluable:
                change.status = .notEvaluable
                notice = SettingsNotice(
                    id: id, date: now, title: "Réglage gardé sans comparaison",
                    body: "Réglage « \(label) » : les 7 jours de surveillance sont passés sans hypoglycémie déclenchante, "
                        + "mais il y a trop peu de mesures pour comparer le temps dans la cible. La valeur \(changed) "
                        + "reste en service.",
                    urgent: false)
            case .rollback(let trigger):
                let afterHypo = SettingsRollbackPolicy.hypoRelated(trigger, watched: watched)
                let target = SettingsRollbackPolicy.target(parameter: change.parameter, previous: change.from,
                                                           current: change.to, afterHypo: afterHypo)
                change.endReason = trigger.reason
                if abs(target - change.to) < 1e-9 {
                    // Jamais plus d'insuline après une hypoglycémie : la valeur la plus prudente reste et on le dit.
                    change.status = .heldCautious
                    // Heure habituelle : le sens n'est pas connu, la phrase ne promet pas ce qui n'est pas prouvé.
                    let known = SettingsRollbackPolicy.hasKnownDirection(change.parameter)
                    notice = SettingsNotice(
                        id: id, date: now, title: known ? "Hypo : réglage prudent conservé" : "Hypo : réglage laissé en service",
                        body: trigger.reason
                            + (trigger == .timeInRangeDrop ? " Une hypoglycémie a eu lieu pendant cette semaine." : "")
                            + " Réglage « \(label) » : "
                            + (known ? "la valeur précédente (\(previous)) donnerait plus d'insuline. La valeur \(changed) "
                                + "reste en service par prudence."
                                : "déplacer une heure habituelle peut avancer ou retarder l'insuline selon le moment, donc "
                                + "rien ne prouve que la valeur précédente (\(previous)) en donnerait moins. La valeur "
                                + "\(changed) reste en service, à toi de décider.")
                            + " Tu peux la changer dans Configuration, Réglages figés et propositions.",
                        urgent: true)
                } else {
                    // En échec, la surveillance continue : nouvel essai à la prochaine mesure.
                    guard restore(change.parameter, from: change.to, to: target, fromVersion: change.fromVersion,
                                  verdict: "retour arrière automatique", now: now) else { return nil }
                    change.status = .rolledBack
                    notice = SettingsNotice(
                        id: id, date: now, title: "Réglage rétabli",
                        body: trigger.reason + " Réglage « \(label) » : la valeur \(previous) est rétablie à la place "
                            + "de \(changed).",
                        urgent: true)
                }
            }
            change.endedAt = now
            queue.changes[i] = change
            write(queue)
            return notice
        }
    }

    // MARK: Interne (sous verrou)

    /// Applique un changement décidé : contrôle (bornes, valeur en service, un par semaine), surveillance écrite,
    /// puis réglage écrit. `proposalIndex` : proposition de la liste d'attente à marquer appliquée.
    private func start(_ proposal: SettingProposal, proposalIndex: Int?, origin: SettingsVersionRecord.Origin,
                       verdict: String, done: String, history: [GlucosePoint], now: Date, queue: Queue) -> Outcome {
        guard pilot.isReadable else { return refused(.unreadable) }
        let current = pilot.current
        if let refusal = SettingsChangePolicy.refusal(
            of: proposal, current: current, changes: changeDates(queue),
            watching: queue.changes.contains { $0.status == .watching }, now: now) {
            return refused(refusal)
        }
        var updated = queue
        let baseline = SettingsRollbackPolicy.baselineTIR(samples: history, before: now)
        let change = AppliedSettingChange(
            id: UUID(), date: now, parameter: proposal.parameter, from: proposal.from, to: proposal.to,
            reason: proposal.reason, fromVersion: current.version, baselineTIR: baseline, status: .watching,
            proposalID: proposalIndex.map { queue.proposals[$0].id })
        if let proposalIndex { updated.proposals[proposalIndex].status = .applied }
        updated.changes.append(change)
        // La surveillance est écrite avant le réglage : jamais un changement appliqué sans surveillance.
        guard write(updated) else { return refused(.unreadable) }
        let setting = SettingChange(parameter: proposal.parameter, from: proposal.from, to: proposal.to,
                                    reason: proposal.reason)
        guard pilot.apply(setting, origin: origin, verdict: verdict, id: change.id, now: now) != nil else {
            write(queue)
            return refused(.unreadable)
        }
        return Outcome(refusal: nil, message: done
            + " Il est surveillé pendant 7 jours, avec retour arrière automatique en cas d'hypoglycémie ou de forte "
            + "baisse du temps dans la cible, sauf si ce retour devait augmenter l'insuline après une hypoglycémie."
            + (baseline == nil ? " Trop peu de glycémies sur les 4 dernières semaines : le temps dans la cible ne "
               + "pourra pas être comparé au septième jour." : ""))
    }

    /// Ramène un seul réglage à `to`. Avec `fromVersion`, passe par `AlgorithmSettingsStore.rollback(to:)` quand
    /// cette version ne diffère des réglages en service que par ce réglage ; sinon écrit ce seul changement.
    private func restore(_ parameter: String, from: Double, to: Double, fromVersion: Int?, verdict: String,
                         now: Date) -> Bool {
        let current = pilot.current
        if let fromVersion, let target = pilot.versions.first(where: { $0.version == fromVersion }) {
            let changes = AlgorithmSettingsStore.rollbackChanges(from: current, to: target)
            if changes.count == 1, changes[0].parameter == parameter, abs(changes[0].to - to) < 1e-9 {
                return pilot.rollback(to: fromVersion, verdict: verdict, now: now)?.accepted == true
                    && abs((pilot.current.value(of: parameter) ?? .nan) - to) < 1e-9
            }
        }
        let change = SettingChange(parameter: parameter, from: from, to: to, reason: verdict)
        return pilot.apply(change, origin: .rollback, verdict: verdict, now: now) != nil
    }

    /// Entrées dont le retour arrière est possible : pour chaque réglage, la dernière entrée qui l'a changé, si
    /// elle ne porte que ce réglage et si sa valeur est toujours en service. Un retour arrière ne se défait pas
    /// d'un geste, sauf celui qui est en surveillance.
    private func restorableIDs(_ history: [SettingsVersionRecord], current: AlgorithmSettings, watched: UUID?) -> Set<UUID> {
        var result = Set<UUID>()
        for name in AlgorithmSettings.parameterNames {
            guard let value = current.value(of: name),
                  let record = history.last(where: { $0.changes.contains { $0.parameter == name } }),
                  record.changes.count == 1, abs(record.changes[0].to - value) < 1e-9,
                  record.origin != .rollback || record.id == watched else { continue }
            result.insert(record.id)
        }
        return result
    }

    /// Dates des changements décidés : la liste d'attente et l'historique des réglages (qui fait foi si la liste
    /// est perdue). Les adoptions de l'ancien bilan et les retours automatiques ne comptent pas.
    private func changeDates(_ queue: Queue) -> [Date] {
        queue.changes.map(\.date)
            + pilot.history.filter { $0.accepted && $0.origin == .claude && !$0.appliedToGhostOnly }.map(\.date)
    }

    /// Ajoute les nouvelles mesures au fichier de surveillance du changement et rend toutes celles de ses 7 jours.
    private func record(_ samples: [GlucosePoint], for change: AppliedSettingChange) -> [GlucosePoint] {
        let saved = (try? Data(contentsOf: watchURL)).flatMap { try? JSONDecoder().decode(Watch.self, from: $0) }
        var byDate: [Date: GlucosePoint] = [:]
        for s in (saved?.changeID == change.id ? saved?.samples ?? [] : []) { byDate[s.date] = s }
        let before = byDate.count
        let end = change.date.addingTimeInterval(SettingsRollbackPolicy.observation)
        for s in samples where s.date >= change.date && s.date < end && s.mgdl.isFinite { byDate[s.date] = s }
        let all = byDate.values.sorted { $0.date < $1.date }
        if byDate.count != before, let data = try? JSONEncoder().encode(Watch(changeID: change.id, samples: all)) {
            try? data.write(to: watchURL, options: .atomic)
        }
        return all
    }

    private func refused(_ refusal: SettingsChangePolicy.Refusal) -> Outcome {
        Outcome(refusal: refusal, message: refusal.message)
    }

    /// Fichier absent ou illisible : liste vide. Un fichier illisible est mis de côté avant toute réécriture.
    private func read() -> Queue {
        guard let data = try? Data(contentsOf: queueURL) else { return Queue() }
        return (try? JSONDecoder().decode(Queue.self, from: data)) ?? Queue()
    }

    @discardableResult
    private func write(_ queue: Queue) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: queueURL), (try? JSONDecoder().decode(Queue.self, from: data)) == nil {
            let aside = queueURL.deletingPathExtension().appendingPathExtension("illisible-\(UUID().uuidString).json")
            guard (try? data.write(to: aside, options: .withoutOverwriting)) != nil else { return false }
        }
        guard let data = try? JSONEncoder().encode(queue) else { return false }
        return (try? data.write(to: queueURL, options: .atomic)) != nil
    }

    private static func insulinNote(_ parameter: String, from: Double, to: Double) -> String {
        (to - from) * SettingsRollbackPolicy.insulinDirection(parameter) > 0
            ? "Attention : cette valeur donne plus d'insuline ou l'envoie plus tôt."
            : "Cette valeur donne moins d'insuline ou l'envoie plus tard."
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func status(_ record: SettingsVersionRecord, change: AppliedSettingChange?) -> String {
        let origin = record.origin == .rollback ? capitalized(record.verdict)
            : (record.appliedToGhostOnly ? "Adopté par l'ancien bilan" : "Appliqué sur décision")
        guard let change else { return origin + "." }
        switch change.status {
        case .watching:
            return origin + ". En surveillance jusqu'au "
                + SettingsChangePolicy.day(change.date.addingTimeInterval(SettingsRollbackPolicy.observation)) + "."
        case .kept:
            return origin + ". Gardé après 7 jours de surveillance."
        case .notEvaluable:
            return origin + ". Gardé après 7 jours, temps dans la cible non comparable."
        case .rolledBack:
            return origin + ". Annulé" + (change.endedAt.map { " le " + SettingsChangePolicy.day($0) } ?? "") + "."
                + (change.endReason.map { " " + $0 } ?? "")
        case .heldCautious:
            return origin + ". Conservé par prudence après une hypoglycémie."
        }
    }
}
