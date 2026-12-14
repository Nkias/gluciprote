import Foundation

// Taille des journaux (v98, tâche 9) : avec 365 jours gardés, la place prise par les fichiers de Loop v4 se surveille.
// Ligne « Taille des journaux : … » dans la section de la tâche 16, sur le dossier de l'App Group en entier.

public enum JournalSizes {
    /// Somme des tailles des fichiers de `directories`, sous-dossiers compris (liens non suivis).
    public static func total(of directories: [URL]) -> Int64 {
        var sum: Int64 = 0
        let fm = FileManager.default
        for directory in directories {
            guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                             options: [], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walker {
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true, let size = values.fileSize else { continue }
                sum += Int64(size)
            }
        }
        return sum
    }

    /// « 1,2 Go », « 340 Mo », « 12 Ko » (unités décimales, virgule française ; moins de 1 000 o : « 800 o »).
    public static func text(_ bytes: Int64) -> String {
        let value = max(bytes, 0)
        if value >= 1_000_000_000 { return decimal(Double(value) / 1_000_000_000) + " Go" }
        if value >= 1_000_000 { return decimal(Double(value) / 1_000_000) + " Mo" }
        if value >= 1_000 { return decimal(Double(value) / 1_000) + " Ko" }
        return "\(value) o"
    }

    /// Un chiffre après la virgule en dessous de 10, entier au-dessus (« 1,2 », « 340 »).
    private static func decimal(_ value: Double) -> String {
        if value >= 10 { return String(Int(value.rounded())) }
        return LoopActions.number((value * 10).rounded() / 10, digits: 1)
    }

    /// Octets du dossier de l'App Group en entier (journaux, caches, archives).
    public static func currentTotal() -> Int64 {
        var roots: [URL] = []
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: GhostJournal.appGroup) {
            roots.append(group)
        } else {
            roots.append(GhostJournal.journalURL.deletingLastPathComponent())
        }
        return total(of: roots)
    }

    /// « Taille des journaux : 340 Mo », sur le dossier de l'App Group en entier.
    public static func line() -> String {
        "Taille des journaux : " + text(currentTotal())
    }
}
