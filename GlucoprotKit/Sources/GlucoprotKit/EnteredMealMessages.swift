import Foundation

/// Textes de l'écran Repas (L3-T6) : fonctions pures, sans effet de bord. Un envoi que Loop n'admet pas dit toujours
/// « Rien n'est parti » ; jamais un succès.
enum EnteredMealMessages {
    /// Délai annulable d'un repas saisi (même valeur que `EnteredMealPolicy.decide`).
    static let countdownSeconds = 20
    /// En dessous de ce seuil, une dose n'est pas comptée comme envoyée.
    static let minimumUnits = 0.0001

    /// Repas saisi repris par le repas automatique en cours.
    /// - alreadySent : unités déjà parties dans l'épisode (nil : inconnu).
    /// - remainder : dose du reste à envoyer après le délai (nil : inconnue).
    /// - admitted : Loop a admis la reprise ; faux : rien ne part.
    static func takeover(alreadySent: Double?, remainder: Double?, admitted: Bool, surplusText: String? = nil) -> String {
        guard admitted else {
            let sent = alreadySent.flatMap { $0 > minimumUnits ? $0 : nil }
            let head = "Rien n'est parti : reprise du repas automatique indisponible"
            return sent.map { "\(head). Déjà parti avant : \(units($0))" } ?? head
        }
        var text: String
        switch (alreadySent.flatMap { $0 > minimumUnits ? $0 : nil }, remainder.flatMap { $0 > minimumUnits ? $0 : nil }) {
        case let (sent?, rest?):
            text = "Déjà parti \(units(sent)), envoi de \(units(rest)) dans \(countdownSeconds) s"
        case (nil, let rest?):
            text = "Rien n'est encore parti, envoi de \(units(rest)) dans \(countdownSeconds) s"
        case let (sent?, nil):
            text = "Déjà parti \(units(sent)), aucun envoi de plus prévu"
        case (nil, nil):
            text = "Repas enregistré : aucune insuline à envoyer pour l'instant"
        }
        if let surplusText { text += ". " + surplusText }
        return text
    }

    /// Refus par Loop : la cause est dite, et rien n'est parti.
    static func refused(cause: String) -> String {
        let trimmed = cause.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.hasPrefix("Aucune insuline envoyée") ? trimmed : "Aucune insuline envoyée : " + trimmed
        return "Rien n'est parti. " + body
    }

    /// Pastille de dose d'un repas de Journée. Un repas d'épisode automatique dont la dose confirmée est lue peu après
    /// l'enregistrement peut n'avoir que la première part : le texte le dit au lieu de la présenter comme la dose du repas.
    static func pillText(automaticEpisode: Bool, deliveredUnits: Double?, mealDate: Date, now: Date,
                         fallback: String, settleDelay: TimeInterval = 180) -> String {
        guard automaticEpisode else { return fallback }
        guard let deliveredUnits, deliveredUnits.isFinite else { return fallback }
        let age = now.timeIntervalSince(mealDate)
        let text = EnteredMealPolicy.deliveryText(deliveredUnits, digits: 2)
        return age >= 0 && age < settleDelay ? "\(text) confirmés, reste en cours" : text
    }

    private static func units(_ value: Double) -> String { EnteredMealPolicy.deliveryText(value, digits: 1) }
}
