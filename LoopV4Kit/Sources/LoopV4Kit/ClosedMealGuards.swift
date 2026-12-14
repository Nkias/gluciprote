//
//  ClosedMealGuards.swift
//  LoopV4Kit
//
//  Relecture R10 (06/12/2026), boucle fermée : admission d'un repas saisi (délai et double dose), plafond du total
//  d'un repas automatique. Logique pure : rien ici ne commande la pompe, aucun verrou n'est assoupli.
//

import Foundation

/// Admission d'un repas saisi dans Gluciprote, après ses 20 s annulables.
public enum EnteredMealAdmission {
    /// Au-delà, la demande est périmée (20 s de délai + marge) : rien ne part.
    public static let maxAge: TimeInterval = 90
    /// Pendant le compte à rebours, les envois automatiques attendent (délai de sécurité si l'app ne dit jamais la fin).
    public static let countdownHold: TimeInterval = 120

    /// nil : la demande peut être examinée par les autres verrous. Sinon la raison, à placer après
    /// « Aucune insuline envoyée : ».
    /// - Parameters:
    ///   - bolusSinceMeal: bolus (quels qu'ils soient) lus depuis l'heure du repas ; nil : journal illisible.
    ///   - lastSend: dernier envoi automatique réellement tenté (corrections, parties de repas).
    public static func refusal(mealDate: Date, now: Date, bolusSinceMeal: Double?, lastSend: Date?) -> String? {
        guard mealDate.timeIntervalSince(now) <= 60 else { return "l'heure du repas saisi est dans le futur." }
        if now.timeIntervalSince(mealDate) > maxAge {
            return "la demande date de plus de 90 s (délai dépassé), refais la saisie si tu veux une dose."
        }
        guard let bolusSinceMeal, bolusSinceMeal.isFinite else {
            return "les doses récentes sont illisibles, dans le doute rien ne part."
        }
        if bolusSinceMeal > 0 { return "une dose est déjà partie depuis la saisie du repas." }
        if let lastSend, lastSend >= mealDate.addingTimeInterval(-1) {
            return "un envoi automatique est déjà parti depuis la saisie du repas."
        }
        return nil
    }

    /// Compte à rebours en cours : corrections et parties de repas automatiques attendent. Une date future suspend.
    public static func suspendsAutoSend(countdownSince: Date?, now: Date) -> Bool {
        guard let countdownSince else { return false }
        return now.timeIntervalSince(countdownSince) < countdownHold
    }
}

/// Plafond du total d'un repas automatique.
public enum AutoMealCeiling {
    /// min(bolus maximum de Loop, plafond de 25 U) ; nil si le bolus maximum est illisible.
    public static func cap(maxBolus: Double?) -> Double? {
        guard let maxBolus, maxBolus.isFinite, maxBolus > 0 else { return nil }
        return min(maxBolus, BolusCeiling.limit)
    }

    /// Total borné et surplus (jamais envoyé seul). nil : plafond illisible.
    public static func split(total: Double, maxBolus: Double?) -> (capped: Double, surplus: Double)? {
        guard total.isFinite, total >= 0, let cap = cap(maxBolus: maxBolus) else { return nil }
        let capped = AutoMealDosing.roundDown(min(total, cap))
        return (capped, max(0, AutoMealDosing.roundDown(total - capped)))
    }

    /// Carte de l'écran Bolus : le surplus demande Face ID.
    public static func surplusText(_ units: Double) -> String {
        "Reste \(LoopActions.number(units)) U à valider avec Face ID : Loop ne l'envoie jamais seul."
    }

    /// Un surplus ne se propose que tant que le repas est récent.
    public static func surplusIsCurrent(_ episode: AutoMealEpisode, now: Date) -> Double? {
        guard let surplus = episode.surplusUnits, surplus.isFinite, surplus >= CorrectionPolicy.pumpStep,
              now.timeIntervalSince(episode.lastEntryAt ?? episode.start) < 3 * 3600 else { return nil }
        return surplus
    }
}
