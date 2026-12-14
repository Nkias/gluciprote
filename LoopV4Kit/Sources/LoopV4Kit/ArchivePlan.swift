import Foundation

// Plan d'archivage des décisions de dosage et du journal des appareils (spec v98 3.2). Calcul pur : quels jours
// archiver, jusqu'où purger, quels fichiers expirent. Règle de sécurité : rien n'est purgé tant qu'un jour manque.
// Les jours sont des clés « AAAA-MM-JJ » en heure locale ; un jour de changement d'heure reste UN fichier.

public enum ArchiveKind: String, CaseIterable, Sendable {
    case dosingDecisions = "dosing-decisions"
    case deviceLog = "device-log"
}

public struct ArchivePlan {
    /// Jours gardés dans la base vivante de LoopKit.
    public static let liveDays = 14
    /// Durée de conservation des archives.
    public static let keptDays = 365
    public static let alertText = "Archivage des journaux en échec depuis 3 jours."
    static let suffix = ".json.lzfse"

    /// « AAAA-MM-JJ » du jour local de la date.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func fileName(for day: DateInterval, calendar: Calendar = .current) -> String {
        dayKey(day.start, calendar: calendar) + suffix
    }

    /// Jours déjà archivés d'après les noms de fichiers (les `.tmp` ne comptent pas).
    public static func archivedDays(files: [String]) -> Set<String> {
        Set(files.filter { $0.hasSuffix(suffix) && parse(String($0.dropLast(suffix.count))) != nil }
            .map { String($0.dropLast(suffix.count)) })
    }

    /// Jours à archiver, du plus ancien au plus récent : de J − 365 à J − 15 (J = aujourd'hui), sans ceux déjà faits.
    public static func daysToArchive(archived: Set<String>, now: Date, calendar: Calendar = .current) -> [DateInterval] {
        let today = calendar.startOfDay(for: now)
        guard let oldest = calendar.date(byAdding: .day, value: -keptDays, to: today),
              let newest = calendar.date(byAdding: .day, value: -(liveDays + 1), to: today) else { return [] }
        var result: [DateInterval] = []
        var day = oldest
        while day <= newest {
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            if !archived.contains(dayKey(day, calendar: calendar)) { result.append(DateInterval(start: day, end: next)) }
            day = next
        }
        return result
    }

    /// Minuit de J − 14, mais seulement si tous les jours jusqu'à J − 15 sont archivés ; sinon nil (rien à purger).
    public static func purgeBefore(archived: Set<String>, now: Date, calendar: Calendar = .current) -> Date? {
        guard daysToArchive(archived: archived, now: now, calendar: calendar).isEmpty else { return nil }
        return calendar.date(byAdding: .day, value: -liveDays, to: calendar.startOfDay(for: now))
    }

    /// Fichiers d'archive de plus de 365 jours (le jour J − 365 est encore gardé).
    public static func expired(files: [String], now: Date, calendar: Calendar = .current) -> [String] {
        guard let limit = calendar.date(byAdding: .day, value: -keptDays, to: calendar.startOfDay(for: now)) else { return [] }
        return files.filter { name in
            guard name.hasSuffix(suffix), let day = parse(String(name.dropLast(suffix.count)), calendar: calendar) else { return false }
            return day < limit
        }
    }

    /// Alerte sur le mur après trois échecs de suite.
    public static func shouldAlert(consecutiveFailures: Int) -> Bool { consecutiveFailures >= 3 }

    private static func parse(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, key.count == 10 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// Jours archivés sans aucune entrée (point 56 de la v99) : aucun fichier d'archive n'est écrit pour eux (il faisait
/// 14 octets, « [] »). Une seule ligne « AAAA-MM-JJ » par jour dans `empty-days.txt` du dossier de l'archive garde le
/// plan complet : sans elle ces jours resteraient « à faire » et la purge de la base vivante ne se déclencherait jamais.
public enum ArchiveEmptyDays {
    public static let fileName = "empty-days.txt"

    /// Jours notés comme vides dans `folder` ; vide si le fichier est absent ou illisible. Les lignes qui ne sont pas
    /// une date sont ignorées.
    public static func read(in folder: URL) -> Set<String> {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(fileName), encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map(String.init).filter(isDayKey))
    }

    /// Ajoute `day` au fichier (créé au besoin). Faux si l'écriture échoue : le jour n'est alors pas compté comme fait.
    @discardableResult
    public static func add(_ day: String, in folder: URL) -> Bool {
        guard isDayKey(day) else { return false }
        let url = folder.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            var data = Data()
            if size > 0 {
                try handle.seek(toOffset: size - 1)
                if let last = try handle.read(upToCount: 1), last.first != 0x0A { data.append(0x0A) }
                try handle.seekToEnd()
            }
            data.append(Data((day + "\n").utf8))
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    /// Noms de fichier d'archive équivalents, à ajouter à la liste des fichiers vus par `ArchivePlan.archivedDays`.
    public static func syntheticFileNames(in folder: URL) -> [String] {
        read(in: folder).map { $0 + ArchivePlan.suffix }
    }

    private static func isDayKey(_ text: String) -> Bool {
        let parts = text.split(separator: "-")
        return text.count == 10 && parts.count == 3 && parts.allSatisfy { Int($0) != nil }
    }
}
