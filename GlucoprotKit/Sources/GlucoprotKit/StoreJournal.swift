import Foundation

/// Journal d'ajouts (JSON Lines) à côté de `glucoprot.json` : une nouvelle glycémie y ajoute une ligne de quelques
/// centaines d'octets au lieu de réécrire tout le fichier (4,3 Mo, environ 288 fois par jour). Le fichier principal
/// garde son format ; il est réécrit en entier (compaction) à chaque autre modification, une fois par jour et
/// quand le journal dépasse `compactionThreshold`. Seules les glycémies ajoutées passent par le journal : toute autre
/// modification (suppression, correction d'un élément) déclenche une compaction, qui est le chemin le plus simple et sûr.
enum AppendJournal {
    /// Taille du journal à partir de laquelle on compacte.
    static let compactionThreshold = 1_000_000

    /// `glucoprot.json` devient `glucoprot.journal.jsonl`.
    static func url(for main: URL) -> URL {
        main.deletingPathExtension().appendingPathExtension("journal.jsonl")
    }

    static func size(of url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    }

    /// Ajoute une ligne par élément (glycémie, ou opération du registre Santé). Retourne les octets écrits, nil si
    /// l'écriture a échoué (l'appelant compacte alors).
    static func append<Line: Encodable>(_ lines: [Line], to url: URL) -> Int? {
        let encoder = JSONEncoder()
        var payload = Data()
        for item in lines {
            guard let line = try? encoder.encode(item) else { return nil }
            payload.append(line)
            payload.append(0x0A)
        }
        guard !payload.isEmpty else { return 0 }
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path), !manager.createFile(atPath: url.path, contents: nil) { return nil }
        guard let handle = try? FileHandle(forUpdating: url) else { return nil }
        defer { try? handle.close() }
        do {
            let end = try handle.seekToEnd()
            // Dernière ligne tronquée par un arrêt brutal : on repart sur une ligne neuve pour ne pas la coller.
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([0x0A]) { payload.insert(0x0A, at: 0) }
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
            return payload.count
        } catch {
            return nil
        }
    }

    /// Glycémies du journal. Tolérant : une ligne illisible (dernière ligne tronquée) est ignorée, un journal absent donne [].
    static func readings(from url: URL) -> [GlucoseReading] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(GlucoseReading.self, from: Data($0)) }
    }

    /// Le fichier principal est en place : les `droppingFirst` premiers octets du journal y sont inclus et sont retirés.
    /// Ce qui a été ajouté après (par l'autre app) reste. Le fichier est vidé, jamais supprimé.
    static func compact(_ url: URL, droppingFirst count: Int) {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        let rest = data.count > count ? Data(data[count...]) : Data()
        try? rest.write(to: url, options: .atomic)
    }

    /// Glycémies du fichier puis du journal, sans doublon d'identifiant, triées par date. Journal vide : liste inchangée.
    static func merged(_ base: [GlucoseReading], _ extra: [GlucoseReading]) -> [GlucoseReading] {
        guard !extra.isEmpty else { return base }
        var seen = Set(base.map(\.id))
        let new = extra.filter { seen.insert($0.id).inserted }
        return new.isEmpty ? base : (base + new).sorted { $0.date < $1.date }
    }
}

extension Store {
    static var journalURL: URL { AppendJournal.url(for: fileURL) }

    /// Fichier principal puis journal rejoué. nil si le fichier principal est absent ou illisible.
    static func loadSnapshot(from url: URL = fileURL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url), var snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        let extra = AppendJournal.readings(from: AppendJournal.url(for: url))
        if !extra.isEmpty { snapshot.glucoseReadings = AppendJournal.merged(snapshot.resolvedReadings, extra) }
        return snapshot
    }

    /// Compaction : écriture atomique du fichier principal, puis seulement ensuite remise à zéro du journal.
    /// `journalSize` : taille du journal relevée avant l'encodage, donc déjà comprise dans `snapshot`.
    static func writeCompacted(_ snapshot: Snapshot, to url: URL = fileURL, journalSize: Int) throws {
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
        AppendJournal.compact(AppendJournal.url(for: url), droppingFirst: journalSize)
        // Une écriture par jour : seul le jour sert.
        if (UserDefaults.standard.object(forKey: StorageKeys.lastCompaction) as? Date).map(Calendar.current.isDateInToday) != true {
            UserDefaults.standard.set(Date.now, forKey: StorageKeys.lastCompaction)
        }
    }

    private var needsCompaction: Bool {
        if AppendJournal.size(of: Self.journalURL) >= AppendJournal.compactionThreshold { return true }
        guard let last = UserDefaults.standard.object(forKey: StorageKeys.lastCompaction) as? Date else { return true }
        return !Calendar.current.isDateInToday(last)
    }

    /// Nouvelles glycémies : une ligne de journal au lieu de la réécriture complète. Réécriture complète quand
    /// l'autre app a écrit entre-temps (fusion), à la compaction quotidienne, au seuil du journal ou en cas d'échec.
    func appendReadings(_ new: [GlucoseReading]) {
        guard !isReloading else { return }
        if let date = Self.fileDate, date > lastSync ?? .distantPast { return save() }
        if needsCompaction { return save() }
        guard AppendJournal.append(new, to: Self.journalURL) != nil else { return save() }
        lastSync = Self.fileDate
    }
}
