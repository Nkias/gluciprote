import Foundation
import GlucoprotArchive

/// Branchement du module d'archivage (V106, lot G). Rien ici n'est appelé par la boucle, les bolus ou la pompe :
/// seul l'écran « Archivage et sauvegardes » crée le moteur. Tant qu'aucune destination n'est activée, le moteur ne
/// lit aucune source et n'écrit aucun fichier.
enum ArchiveCenter {
    static let folderName = "GlucoprotArchive"
    /// Chemin du dossier dans le conteneur de l'app, tel que l'export complet l'écarte (`FullBackup.localExclusions`).
    static let exportExclusion = "Library/Application Support/\(folderName)"

    /// Dossier des lots chiffrés et de leur file d'attente. Le Mac vient y chercher les lots.
    static var folder: URL {
        URL.applicationSupportDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    static let engine = ArchiveEngine(
        folder: folder,
        sources: [JournalSource(id: "alertes") { try alertEvents(UserDefaults(suiteName: AppGroup.identifier)) }],
        drive: GoogleDriveDestination(),
        keys: KeychainKeyStore())

    /// Journal des messages d'alerte, en lecture seule. La liste enregistrée est reprise champ par champ, sans
    /// dépendre de la forme exacte d'un message : un champ ajouté plus tard est archivé lui aussi.
    static func alertEvents(_ defaults: UserDefaults?) throws -> [ArchiveEvent] {
        guard let defaults else { throw ArchiveError.storage("Journal des messages inaccessible.") }
        guard let data = defaults.data(forKey: AlertInbox.listKey) else { return [] }
        let unreadable = ArchiveError.storage("Journal des messages illisible.")
        guard let records = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw unreadable }
        return try records.map { record in
            // La date est celle qu'écrit `JSONEncoder` par défaut : des secondes depuis le 1er janvier 2001.
            guard let id = record["id"] as? String, !id.isEmpty,
                  let date = record["date"] as? NSNumber, !isBoolean(date) else { throw unreadable }
            var fields: [String: String] = [:]
            for (key, value) in record where key != "id" && key != "date" {
                fields[key] = text(value)
            }
            return ArchiveEvent(id: id, date: Date(timeIntervalSinceReferenceDate: date.doubleValue), kind: "message", fields: fields)
        }
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// Valeur d'un champ, en texte. Une valeur composée est gardée en JSON : rien n'est perdu.
    private static func text(_ value: Any) -> String? {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return isBoolean(number) ? (number.boolValue ? "oui" : "non") : number.stringValue
        case is NSNull:
            return nil
        default:
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}
