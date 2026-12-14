import Foundation

// Réglages partagés (UserDefaults de l'App Group) : iOS les relit en entier à chaque ouverture, ils doivent rester
// petits. Mesure au lancement : total et clés trop grosses (v98, tâche 6).

public enum SharedDefaultsBudget {
    public static let totalLimit = 1_000_000
    public static let keyLimit = 100_000

    /// Taille totale (en octets, format binaire de liste de propriétés) et clés de plus de `keyLimit`.
    public static func report(_ defaults: UserDefaults) -> (total: Int, oversized: [(key: String, bytes: Int)]) {
        var total = 0
        var oversized: [(key: String, bytes: Int)] = []
        for (key, value) in defaults.dictionaryRepresentation() {
            guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { continue }
            total += data.count
            if data.count > keyLimit { oversized.append((key: key, bytes: data.count)) }
        }
        return (total, oversized.sorted { $0.bytes > $1.bytes })
    }

    /// « Réglages partagés : 12 Ko » pour la section de la tâche 16.
    public static func line(_ defaults: UserDefaults) -> String {
        "Réglages partagés : \((report(defaults).total + 500) / 1000) Ko"
    }
}
