import Foundation

// Lecture et écriture des archives (LZFSE) des décisions de dosage et du journal des appareils. LoopV4Kit manipule des
// objets JSON : les types de LoopKit sont décodés côté Loop seulement. Jamais dans le chemin de la boucle.

/// Une archive est un tableau JSON d'entrées, compressé en LZFSE. Une journée sans entrée n'a pas de fichier
/// (`ArchiveEmptyDays`) ; les anciens fichiers vides de 14 octets restent lisibles.
public enum ArchiveCodec {
    public static func compress(_ json: Data) -> Data? {
        try? (json as NSData).compressed(using: .lzfse) as Data
    }

    /// Entrées d'une archive compressée, chacune en JSON ; nil si l'archive est illisible.
    public static func entries(inCompressed data: Data) -> [Data]? {
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return entries(inJSON: json)
    }

    /// Entrées d'un tableau JSON (export de LoopKit) ; nil si ce n'est pas un tableau d'objets.
    public static func entries(inJSON json: Data) -> [Data]? {
        guard let array = try? JSONSerialization.jsonObject(with: json) as? [Any] else { return nil }
        var result: [Data] = []
        for item in array {
            guard item is [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]) else { return nil }
            result.append(data)
        }
        return result
    }
}

public enum ArchiveWriter {
    /// Écrit l'archive d'un jour : `.tmp`, relecture, comptage, renommage seulement si le compte est celui de l'export.
    /// Rend le nombre d'entrées archivées (0 : journée vide, aucun fichier écrit), ou nil (rien d'écrit, base à garder intacte). `readBack` : pour les tests.
    public static func write(json: Data, day: DateInterval, kind: ArchiveKind, directory: URL, calendar: Calendar = .current,
                             readBack: (Data) -> [Data]? = { ArchiveCodec.entries(inCompressed: $0) }) -> Int? {
        guard let exported = ArchiveCodec.entries(inJSON: json), let compressed = ArchiveCodec.compress(json) else { return nil }
        let folder = directory.appendingPathComponent(kind.rawValue, isDirectory: true)
        // Journée sans entrée : aucun fichier d'archive (point 56), seulement une ligne dans `empty-days.txt`.
        if exported.isEmpty {
            return ArchiveEmptyDays.add(ArchivePlan.dayKey(day.start, calendar: calendar), in: folder) ? 0 : nil
        }
        let final = folder.appendingPathComponent(ArchivePlan.fileName(for: day, calendar: calendar))
        let temporary = final.appendingPathExtension("tmp")
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try? manager.removeItem(at: temporary)
            try compressed.write(to: temporary, options: .atomic)
            let stored = try Data(contentsOf: temporary)
            guard let again = readBack(stored), again.count == exported.count else {
                try? manager.removeItem(at: temporary)
                return nil
            }
            if manager.fileExists(atPath: final.path) { try manager.removeItem(at: final) }
            try manager.moveItem(at: temporary, to: final)
            return exported.count
        } catch {
            try? manager.removeItem(at: temporary)
            return nil
        }
    }
}

public struct ArchiveReader {
    public let directory: URL
    private let calendar: Calendar

    /// `directory` : le dossier `archives` (sous-dossiers `dosing-decisions` et `device-log`).
    public init(directory: URL, calendar: Calendar = .current) {
        self.directory = directory
        self.calendar = calendar
    }

    /// Décisions de dosage de la plage : archives des jours demandés, puis `live` (base vivante), sans doublon
    /// (clé : `modificationCounter` et `date`).
    public func decisions(from: Date, to: Date, live: [Data]) -> [Data] {
        merged(.dosingDecisions, from: from, to: to, live: live, keyFields: ["modificationCounter", "date"])
    }

    /// Journal des appareils de la plage, sans doublon (clé : `timestamp` et `message`).
    public func deviceLog(from: Date, to: Date, live: [Data]) -> [Data] {
        merged(.deviceLog, from: from, to: to, live: live, keyFields: ["timestamp", "message"])
    }

    private func merged(_ kind: ArchiveKind, from: Date, to: Date, live: [Data], keyFields: [String]) -> [Data] {
        var seen = Set<String>()
        var result: [Data] = []
        func add(_ entry: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: entry) as? [String: Any] else { return }
            let key = keyFields.map { field in
                object[field].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys]) }
                    .map { String(decoding: $0, as: UTF8.self) } ?? "-"
            }.joined(separator: "|")
            if seen.insert(key).inserted { result.append(entry) }
        }
        let folder = directory.appendingPathComponent(kind.rawValue, isDirectory: true)
        var day = calendar.startOfDay(for: from)
        repeat {
            let name = ArchivePlan.dayKey(day, calendar: calendar) + ArchivePlan.suffix
            // Un fichier absent ou illisible : ce jour-là n'apporte rien, les autres jours restent lus.
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
               let entries = ArchiveCodec.entries(inCompressed: data) {
                entries.forEach(add)
            }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        } while day < to
        live.forEach(add)
        return result
    }
}
