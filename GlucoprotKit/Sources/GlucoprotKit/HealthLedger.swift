import Foundation

/// Qui écrit : l'app seule, ou l'app embarquée dans Loop.
enum HealthSource: String, Codable { case standalone, inLoop }

enum HealthRole: Equatable {
    case writer
    case readOnly(reason: String)

    /// `.inLoop` écrit toujours. `.standalone` n'écrit que si Loop n'a pas donné signe de vie depuis plus de 7 jours.
    static func resolve(current: HealthSource, inLoopHeartbeat: Date?, now: Date) -> HealthRole {
        if current == .inLoop { return .writer }
        guard let heartbeat = inLoopHeartbeat, now.timeIntervalSince(heartbeat) <= 7 * 86_400 else { return .writer }
        return .readOnly(reason: "C'est Gluciprote dans Loop qui écrit dans Santé : active et autorise l'écriture dans Loop › Gluciprote › Configuration › Santé.")
    }
}

/// Échantillon déjà présent dans Santé (lu au premier passage pour ne rien écrire en double).
struct HealthExistingSample: Hashable {
    var kind: HealthKind
    var date: Date
    var value: Double
}

enum HealthOp: Equatable {
    case save(HealthRecord, version: Int)
    case replace(HealthRecord, version: Int)
    case delete(syncID: String, kind: HealthKind)
    /// Changement qui revient à l'autre source : on ne touche pas à ses échantillons.
    case deferred(syncID: String)
}

/// Registre de ce qui est déjà écrit dans Santé, partagé entre l'app seule et l'app dans Loop (App Group).
struct HealthLedger: Codable {
    struct Entry: Codable, Equatable {
        var fingerprint: Int
        /// Version HealthKit monotone (1 au premier save, +1 à chaque replace) : c'est elle qui part dans HKMetadataKeySyncVersion.
        var version: Int
        var source: HealthSource
        var kind: HealthKind
        /// Date du record, pour ne jamais supprimer ce qui sort de la fenêtre calculée.
        var start: Date = .distantPast
        /// Échantillon trouvé dans Santé sans que nous l'ayons écrit : on ne le remplace ni ne le supprime.
        var adopted: Bool = false

        init(fingerprint: Int, version: Int, source: HealthSource, kind: HealthKind, start: Date = .distantPast, adopted: Bool = false) {
            self.fingerprint = fingerprint; self.version = version; self.source = source
            self.kind = kind; self.start = start; self.adopted = adopted
        }

        // Décodage tolérant : un champ ajouté plus tard ne doit jamais faire perdre le registre.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            fingerprint = try c.decode(Int.self, forKey: .fingerprint)
            version = try c.decode(Int.self, forKey: .version)
            source = try c.decode(HealthSource.self, forKey: .source)
            kind = try c.decode(HealthKind.self, forKey: .kind)
            start = try c.decodeIfPresent(Date.self, forKey: .start) ?? .distantPast
            adopted = try c.decodeIfPresent(Bool.self, forKey: .adopted) ?? false
        }
    }

    /// Les échantillons antérieurs ne sont jamais écrits.
    var activation: Date = .distantPast
    var entries: [String: Entry] = [:]
    var lastWritten: Date?

    init(activation: Date = .distantPast, entries: [String: Entry] = [:], lastWritten: Date? = nil) {
        self.activation = activation; self.entries = entries; self.lastWritten = lastWritten
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activation = try c.decodeIfPresent(Date.self, forKey: .activation) ?? .distantPast
        entries = try c.decodeIfPresent([String: Entry].self, forKey: .entries) ?? [:]
        lastWritten = try c.decodeIfPresent(Date.self, forKey: .lastWritten)
    }

    private static let suiteName = AppGroup.identifier
    /// Ancien emplacement (UserDefaults de l'App Group) : relu une seule fois, puis retiré.
    static let defaultsKey = StorageKeys.healthLedger

    /// Après le premier passage, seuls les 30 derniers jours sont recalculés (et peuvent être supprimés).
    static let recentWindow: TimeInterval = 30 * 86_400
    /// Les entrées plus anciennes sont oubliées : elles sont hors de la fenêtre, plus rien ne les touche.
    static let retention: TimeInterval = 35 * 86_400

    /// Début de la fenêtre du passage : tout l'historique au premier passage (registre absent ou vide), 30 jours ensuite.
    static func window(saved: HealthLedger?, now: Date) -> Date {
        guard let saved, !saved.entries.isEmpty else { return .distantPast }
        return now.addingTimeInterval(-recentWindow)
    }

    /// Retire les entrées de plus de 35 jours. Celles sans date (ancien format) restent : on ne sait pas
    /// si leur record est encore dans la fenêtre, et l'oublier le ferait réécrire.
    mutating func purge(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retention)
        entries = entries.filter { $0.value.start == .distantPast || $0.value.start >= cutoff }
    }

    /// Gluciprote dans Loop a pris le relais : les entrées de l'app seule deviennent les siennes, adoptées.
    /// Leurs échantillons portent la source de l'app seule, que Loop ne peut ni modifier ni supprimer : on ne
    /// les touche plus, et on ne les renvoie pas (pas de doublon). Renvoie vrai si une entrée a changé.
    mutating func adoptStandaloneEntries() -> Bool {
        var changed = false
        for (syncID, entry) in entries where entry.source == .standalone {
            var adopted = entry
            adopted.source = .inLoop
            adopted.adopted = true
            entries[syncID] = adopted
            changed = true
        }
        return changed
    }

    /// Opérations à faire pour amener Santé à `records` (fenêtre commençant à `since`). Ne modifie pas le registre : `confirm` après chaque écriture réussie.
    func plan(records: [HealthRecord], source: HealthSource, existing: [HealthExistingSample] = [],
              since: Date = .distantPast) -> [HealthOp] {
        var ops: [HealthOp] = []
        var present = Set<String>()
        let existing = ExistingIndex(existing)
        for record in records where record.start >= activation {
            present.insert(record.syncID)
            if let entry = entries[record.syncID] {
                if entry.fingerprint == record.fingerprint { continue }
                ops.append(entry.source == source && !entry.adopted ? .replace(record, version: entry.version + 1) : .deferred(syncID: record.syncID))
            } else if !Self.isAlreadyIn(existing, record) {
                ops.append(.save(record, version: 1))
            }
        }
                // Seules les entrées dans la fenêtre peuvent être supprimées : les autres sont simplement hors des records.
        for (syncID, entry) in entries.sorted(by: { $0.key < $1.key }) where !present.contains(syncID) && entry.start >= since {
            ops.append(entry.source == source && !entry.adopted ? .delete(syncID: syncID, kind: entry.kind) : .deferred(syncID: syncID))
        }
        return ops
    }

    /// Inscrit comme écrits (version 1) les records déjà présents dans Santé, pour ne pas les renvoyer.
    mutating func markExisting(_ records: [HealthRecord], existing: [HealthExistingSample], source: HealthSource) {
        let existing = ExistingIndex(existing)
        for record in records where record.start >= activation && entries[record.syncID] == nil && Self.isAlreadyIn(existing, record) {
            entries[record.syncID] = Entry(fingerprint: record.fingerprint, version: 1, source: source, kind: record.kind, start: record.start, adopted: true)
        }
    }

    /// À appeler une fois l'opération réellement écrite dans Santé.
    mutating func confirm(_ op: HealthOp, source: HealthSource) {
        switch op {
        case .save(let record, let version), .replace(let record, let version):
            entries[record.syncID] = Entry(fingerprint: record.fingerprint, version: version, source: source, kind: record.kind, start: record.start)
        case .delete(let syncID, _):
            entries[syncID] = nil
        case .deferred:
            return
        }
        lastWritten = Date()
    }

    /// Fichier JSON de l'App Group, à côté des données partagées (`Store.sharedURL`) ; dossier de l'app sans App Group.
    static var fileURL: URL {
        let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)?
            .appendingPathComponent("Library/Application Support/Glucoprot", isDirectory: true)
            ?? URL.applicationSupportDirectory.appendingPathComponent("Glucoprot", isDirectory: true)
        return directory.appendingPathComponent("health-ledger.json")
    }

    /// Lit le fichier puis rejoue son journal ; à défaut de fichier, reprend une fois le registre de UserDefaults,
    /// l'écrit dans le fichier, puis retire la clé.
    static func load(from url: URL = fileURL, defaults: UserDefaults? = UserDefaults(suiteName: suiteName)) -> HealthLedger? {
        if FileManager.default.fileExists(atPath: url.path) {
            // Seuls les octets sont lus sous verrou : le décodage de plusieurs Mo se fait après.
            let (main, journal) = locked(url) { bytes(url) }
            return decoded(main, journal)
        }
        guard let data = defaults?.data(forKey: defaultsKey),
              let ledger = try? JSONDecoder().decode(HealthLedger.self, from: data) else { return nil }
        // La clé n'est retirée qu'une fois le fichier écrit : rien n'est perdu si l'écriture échoue.
        if ledger.save(to: url) { defaults?.removeObject(forKey: defaultsKey) }
        return ledger
    }

    /// Écrit ce registre comme nouvel état complet et vide le journal.
    @discardableResult
    func save(to url: URL = fileURL) -> Bool {
        Self.locked(url) { write(to: url) }
    }

    // MARK: Journal d'ajouts

    // Le registre pèse plusieurs Mo : une écriture ou une suppression confirmée ajoute une ligne à
    // `health-ledger.journal.jsonl` (`AppendJournal`) au lieu de le réécrire. Le fichier principal garde son
    // format. Le dossier est partagé entre Loop et Gluciprote : lectures et écritures passent par un verrou, et
    // toute réécriture complète repart de ce qui est sur le disque, pas d'une copie en mémoire.

    /// Ligne du journal : état d'une entrée après une opération confirmée (`entry` absente : supprimée).
    private struct Line: Codable {
        var id: String
        var entry: Entry?
        var at: Date
    }

    /// Inscrit les entrées `syncIDs` telles qu'elles sont dans ce registre (après `confirm`). Sans fichier
    /// principal ou si l'ajout échoue, le fichier est réécrit en entier. Faux si rien n'a pu être écrit.
    @discardableResult
    func persist(_ syncIDs: [String], to url: URL = fileURL) -> Bool {
        let lines = syncIDs.map { Line(id: $0, entry: entries[$0], at: lastWritten ?? .now) }
        let appended = Self.locked(url) {
            FileManager.default.fileExists(atPath: url.path)
                && AppendJournal.append(lines, to: AppendJournal.url(for: url)) != nil
        }
        if appended { return true }
        return Self.update(url, fallback: self) { ledger in lines.forEach { ledger.apply($0) } }
    }

    /// Compaction : relit le disque (fichier et journal), applique `change`, écrit le fichier de façon atomique
    /// puis seulement ensuite vide le journal. `fallback` sert de base si le fichier est absent ou illisible.
    @discardableResult
    static func update(_ url: URL = fileURL, fallback: HealthLedger? = nil,
                       _ change: (inout HealthLedger) -> Void = { _ in }) -> Bool {
        // Le dossier doit exister pour que le verrou existe.
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return locked(url) {
            var ledger: HealthLedger
            let (main, journal) = bytes(url)
            if let disk = decoded(main, journal) {
                ledger = disk
            } else if let fallback {
                ledger = fallback
                ledger.replay(journal)
            } else {
                return false
            }
            change(&ledger)
            return ledger.write(to: url)
        }
    }

    /// Une fois par jour ou quand le journal dépasse le seuil : oublie les entrées anciennes et compacte.
    static func compactIfNeeded(_ url: URL = fileURL, now: Date = .now) {
        let size = AppendJournal.size(of: AppendJournal.url(for: url))
        guard size > 0 else { return }
        let written = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if size < AppendJournal.compactionThreshold, let written, Calendar.current.isDate(written, inSameDayAs: now) { return }
        update(url) { $0.purge(now: now) }
    }

    /// Contenu du fichier principal et du journal. À appeler sous verrou : une compaction passée entre les deux
    /// lectures ferait perdre les lignes du journal.
    private static func bytes(_ url: URL) -> (main: Data?, journal: Data?) {
        (try? Data(contentsOf: url), try? Data(contentsOf: AppendJournal.url(for: url)))
    }

    /// Fichier principal puis journal. nil si le fichier est absent ou illisible.
    private static func decoded(_ main: Data?, _ journal: Data?) -> HealthLedger? {
        guard let main, var ledger = try? JSONDecoder().decode(HealthLedger.self, from: main) else { return nil }
        ledger.replay(journal)
        return ledger
    }

    /// Tolérant : une ligne illisible (dernière ligne tronquée par un arrêt brutal) est ignorée.
    private mutating func replay(_ journal: Data?) {
        guard let data = journal else { return }
        let decoder = JSONDecoder()
        for line in data.split(separator: 0x0A) {
            if let line = try? decoder.decode(Line.self, from: Data(line)) { apply(line) }
        }
    }

    private mutating func apply(_ line: Line) {
        entries[line.id] = line.entry
        lastWritten = max(lastWritten ?? line.at, line.at)
    }

    /// Écriture atomique du fichier principal ; le journal n'est vidé qu'après sa réussite. À appeler sous verrou.
    private func write(to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return false
        }
        let journal = AppendJournal.url(for: url)
        AppendJournal.compact(journal, droppingFirst: AppendJournal.size(of: journal))
        return true
    }

    /// Verrou entre processus (Loop et Gluciprote), tenu le temps d'une lecture ou d'une écriture seulement.
    private static func locked<T>(_ url: URL, _ body: () -> T) -> T {
        let descriptor = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o644)
        if descriptor >= 0 { flock(descriptor, LOCK_EX) }
        defer { if descriptor >= 0 { close(descriptor) } }
        return body()
    }

    /// Même nature, à 3 min près, et valeur proche (0,5 g, 0,05 U, 1 mg/dL, 1 kcal, 0,05 kg).
    private static func isAlreadyIn(_ existing: ExistingIndex, _ record: HealthRecord) -> Bool {
        let tolerance: Double
        switch record.kind {
        case .carbs, .protein, .fat: tolerance = 0.5
        case .bolus, .basal, .weight: tolerance = 0.05
        case .glucose, .energy: tolerance = 1
        }
        return existing.near(record.kind, record.start).contains {
            abs($0.date.timeIntervalSince(record.start)) <= 180 && abs($0.value - record.value) <= tolerance
        }
    }
}

/// Échantillons existants rangés par nature et par minute : un record n'est comparé qu'aux échantillons
/// des minutes voisines (±3 min), pas à tout l'historique (premier passage linéaire, et non quadratique).
private struct ExistingIndex {
    private var buckets: [HealthKind: [Int: [HealthExistingSample]]] = [:]

    init(_ samples: [HealthExistingSample]) {
        for sample in samples {
            buckets[sample.kind, default: [:]][Self.minute(sample.date), default: []].append(sample)
        }
    }

    /// Même nature, dans les minutes qui peuvent contenir un échantillon à 180 s ou moins de `date`.
    func near(_ kind: HealthKind, _ date: Date) -> [HealthExistingSample] {
        guard let byMinute = buckets[kind] else { return [] }
        let minute = Self.minute(date)
        return (minute - 3...minute + 3).flatMap { byMinute[$0] ?? [] }
    }

    private static func minute(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 60).rounded(.down))
    }
}
