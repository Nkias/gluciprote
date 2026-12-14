import Foundation

// Journal en fichiers par jour (v98, tâche 7) : une ligne JSON par enregistrement, dans `<préfixe>-AAAA-MM-JJ.jsonl`
// (jour UTC). Ajouter une ligne n'écrit que le fichier du jour, par `JournalWriter` (jamais de réécriture entière à
// chaque boucle) ; lire une plage ne touche que les fichiers de ces jours ; la purge par âge supprime des fichiers.
// Une ligne illisible (version plus récente, écriture coupée) est ignorée à la lecture et gardée telle quelle à la
// réécriture : jamais perdue.

public struct DailyJournal<Line: Codable> {
    public let directory: URL
    public let prefix: String
    public let retentionDays: Double?
    private let writer: JournalWriter
    private let dateOf: ((Line) -> Date)?

    /// - Parameters:
    ///   - retentionDays: nil : rien n'est purgé par l'âge.
    ///   - dateOf: date d'une ligne ; permet à `lines(from:to:)` de filtrer finement et à la purge de couper un jour
    ///     à cheval sur la limite.
    public init(directory: URL, prefix: String, retentionDays: Double?, dateOf: ((Line) -> Date)? = nil,
                writer: JournalWriter = .shared) {
        self.directory = directory
        self.prefix = prefix
        self.retentionDays = retentionDays
        self.dateOf = dateOf
        self.writer = writer
    }

    // MARK: Noms de fichiers

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Jour UTC « AAAA-MM-JJ ». Une date incohérente (non finie, avant 1970, après 2100) tombe sur le jour limite.
    static func dayName(of date: Date) -> String {
        let seconds = date.timeIntervalSince1970
        let clamped = seconds.isFinite ? min(max(seconds, 0), 4_102_358_400) : 0
        let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: clamped))
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    public func fileURL(for date: Date) -> URL {
        directory.appendingPathComponent("\(prefix)-\(Self.dayName(of: date)).jsonl")
    }

    /// Fichiers du journal, du plus ancien au plus récent (le nom porte le jour).
    public func files() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix + "-") && $0.hasSuffix(".jsonl") }.sorted()
            .map { directory.appendingPathComponent($0) }
    }

    private func dayOfFile(_ url: URL) -> String {
        String(url.deletingPathExtension().lastPathComponent.dropFirst(prefix.count + 1))
    }

    // MARK: Écriture

    /// Ajoute `line` au fichier du jour de `now`, sur la file d'écriture : l'appelant ne bloque pas.
    public func append(_ line: Line, now: Date) {
        guard let data = try? Self.encoder.encode(line) else { return }
        writer.append(data, to: fileURL(for: now), journal: prefix)
    }

    // MARK: Lecture

    /// Lignes des fichiers dont le jour va de celui de `from` à celui de `to` (inclus), dans l'ordre des fichiers
    /// puis des lignes ; si `dateOf` est connu, seules celles datées dans [`from`, `to`].
    public func lines(from: Date, to: Date) -> [Line] {
        writer.flush()
        let first = Self.dayName(of: from), last = Self.dayName(of: to)
        var out: [Line] = []
        for url in files() {
            let day = dayOfFile(url)
            guard day >= first, day <= last else { continue }
            out += read(url)
        }
        if let dateOf { out = out.filter { dateOf($0) >= from && dateOf($0) <= to } }
        return out
    }

    /// Toutes les lignes (écran du journal, export).
    public func allLines() -> [Line] {
        writer.flush()
        return files().flatMap { read($0) }
    }

    /// Lignes des `count` derniers fichiers (jours) présents.
    public func lastFiles(_ count: Int) -> [Line] {
        writer.flush()
        return files().suffix(count).flatMap { read($0) }
    }

    func read(_ url: URL) -> [Line] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        JournalWriter.bytesRead.add(data.count)
        let decoder = Self.decoder
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Line.self, from: Data($0)) }
    }

    // MARK: Purge

    /// Purge par âge : fichiers entièrement plus vieux que `retentionDays` supprimés ; le jour à cheval est coupé
    /// ligne à ligne si `dateOf` est connu. Renvoie le nombre de fichiers supprimés.
    @discardableResult
    public func purge(now: Date) -> Int {
        writer.flush()
        return purgeUnflushed(now: now)
    }

    /// Même purge, sans attendre : sur la file d'écriture, après les ajouts déjà en file (jamais dans la boucle).
    public func purgeLater(now: Date) {
        let copy = self
        writer.perform { _ = copy.purgeUnflushed(now: now) }
    }

    private func purgeUnflushed(now: Date) -> Int {
        guard let retentionDays, retentionDays.isFinite else { return 0 }
        let cutoff = now.addingTimeInterval(-retentionDays * 86400)
        let cutoffDay = Self.dayName(of: cutoff)
        var removed = 0
        for url in files() {
            let day = dayOfFile(url)
            if day < cutoffDay {
                if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
            } else if day == cutoffDay, let dateOf {
                _ = rewrite(url) { dateOf($0) >= cutoff }
            }
        }
        return removed
    }

    /// Réécrit chaque fichier sans les lignes pour lesquelles `keep` est faux (fichier vide : supprimé). Les lignes
    /// illisibles sont gardées. Renvoie le nombre de lignes retirées.
    @discardableResult
    public func removeLines(where remove: (Line) -> Bool) -> Int {
        writer.flush()
        return files().reduce(0) { $0 + rewrite($1) { !remove($0) } }
    }

    private func rewrite(_ url: URL, keep: (Line) -> Bool) -> Int {
        guard let data = try? Data(contentsOf: url) else { return 0 }
        let decoder = Self.decoder
        var kept: [Data] = []
        var dropped = 0
        for raw in data.split(separator: 0x0A) {
            if let line = try? decoder.decode(Line.self, from: Data(raw)), !keep(line) { dropped += 1 } else { kept.append(Data(raw)) }
        }
        guard dropped > 0 else { return 0 }
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            var out = Data()
            for line in kept { out.append(line); out.append(0x0A) }
            try? out.write(to: url, options: .atomic)
        }
        return dropped
    }

    /// Écrit directement (sans file) toutes les lignes d'un jour : reprise d'un ancien fichier unique (migration).
    func writeDay(_ date: Date, lines: [Line]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var out = Data()
        for line in lines { out.append(try Self.encoder.encode(line)); out.append(0x0A) }
        try out.write(to: fileURL(for: date), options: .atomic)
    }

    /// Dates en secondes depuis 2001 (encodage par défaut), sans perte de précision.
    static var encoder: JSONEncoder { JSONEncoder() }
    static var decoder: JSONDecoder { JSONDecoder() }
}
