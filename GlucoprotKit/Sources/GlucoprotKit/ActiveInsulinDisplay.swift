import Foundation

/// Insuline active à l'écran (point 6 de la v100, décision du 15/12/2026) : jamais négative.
///
/// Loop compte l'insuline nette par rapport à la basale programmée : une basale coupée donne une valeur
/// négative. À l'écran, l'utilisateur veut lire « 0 U ». Règle d'AFFICHAGE seulement : les calculs (bolus, prévisions,
/// garde-fous) et les exports gardent la valeur brute. À appliquer au moment de mettre le texte en forme,
/// jamais à la source d'une valeur qui sert aussi à un calcul.
///
/// Les cibles qui ne dépendent pas de GlucoprotKit (LoopV4Kit, extension d'état, montre) recopient cette règle
/// localement, avec un renvoi vers ce fichier.
public enum ActiveInsulinDisplay {
    /// Valeur à montrer : 0 si l'insuline active est négative ou vaut -0, sinon la valeur inchangée.
    /// Une valeur non numérique (NaN) est rendue telle quelle.
    public static func shown(_ units: Double) -> Double {
        if units.isNaN { return units }
        return units > 0 ? units : 0
    }

    /// Même règle pour une valeur absente.
    public static func shown(_ units: Double?) -> Double? {
        units.map { shown($0) }
    }
}
