// Petits outils communs aux fichiers de données : clés de stockage, journal système, décodage tolérant.
import Foundation
import os

/// Clés de UserDefaults et du trousseau. Les valeurs ne changent jamais : les changer ferait perdre les données.
enum StorageKeys {
    static let lastCompaction = "store.lastCompaction"
    /// Export vers le Mac (V104) : dernier partage abouti, et début du décompte sans export.
    static let lastExport = "glucoprot.export.lastSuccess"
    static let exportTrackingSince = "glucoprot.export.trackingSince"
    static let sharedFileMerged = "store.shared.merged.2"
    static let weightsSeeded = "weights.seeded.3.15"
    static let foodsMigration32 = "foods.migration.3.2"
    static let deletedWeights = "glucoprot.weights.deleted"
    static let deletedForecasts = "glucoprot.forecasts.deleted"
    /// Liens repas → glucides de Loop (`LoopMealLog.links`), App Group.
    static let loopCarbLinks = "glucoprot.meals.loopCarbLinks"
    static let claudeHistoryMerged = "claudeHistory.shared.merged"
    static let healthLedger = "glucoprot.health.ledger"
    static let healthHeartbeat = "glucoprot.health.inLoopHeartbeat"
    static let libreBackoff = "glucoprot.libre.backoff"
    static let libreEmail = "libre.email"
    static let librePassword = "libre.password"
    static let libreSession = "libre.session"
}

enum Log {
    static let store = Logger(subsystem: "Gluciprote", category: "Store")
    static let libre = Logger(subsystem: "Gluciprote", category: "LibreLinkUp")
}

/// Élément d'une liste lue un par un : toujours décodé (l'élément est consommé), nil si illisible.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension Array where Element == GlucoseReading {
    var isSortedByDate: Bool {
        var previous = Date.distantPast
        for reading in self {
            if reading.date < previous { return false }
            previous = reading.date
        }
        return true
    }

    /// La liste elle-même si elle est déjà triée (aucune copie), sinon triée par date.
    var sortedByDate: [GlucoseReading] {
        isSortedByDate ? self : sorted { $0.date < $1.date }
    }
}

enum UnreadableFile {
    /// Copie un fichier de données illisible (et son journal d'ajouts) à côté, avant toute réécriture, sans rien
    /// effacer. Faux si une copie a échoué : l'appelant ne doit alors pas écrire.
    static func preserve(_ url: URL) -> Bool {
        let base = url.deletingPathExtension()
        let manager = FileManager.default
        for (source, name) in [(url, "backup.json"), (AppendJournal.url(for: url), "backup.journal.jsonl")]
        where manager.fileExists(atPath: source.path) {
            var target = base.appendingPathExtension(name)
            if manager.fileExists(atPath: target.path) {
                target = base.appendingPathExtension("\(UUID().uuidString).\(name)")
            }
            do { try manager.copyItem(at: source, to: target) } catch { return false }
        }
        return true
    }
}
