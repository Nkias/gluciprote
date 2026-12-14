//
//  DeclaredDosePolicy.swift
//  LoopV4Kit
//
//  Quelles doses comptent dans Loop, selon qui pilote la pompe ? (v98, point 14 de la spec, 06/12/2026)
//  Bug du 06/12/2026 : un bolus de 6,9 U réellement délivré par la pompe, puis la même dose déclarée à la main,
//  ont été comptés tous les deux. L'insuline active était doublée.
//  Règle :
//  - pompe pilotée par Gluciprote : seules les doses injectées comptent ; un bolus déclaré (stylo, PDM) y est un
//    doublon probable, il est retiré de Loop (et gardé au journal, marqué « effacé dans Loop ») ;
//  - pompe pilotée par le PDM ou une appli tierce : seules les doses déclarées comptent, rien n'est retiré.
//  Un bolus programmé sur le PDM ou la pompe (`pumpProgrammed`) a été injecté par la pompe : il n'est jamais retiré.
//  Garde-fous : seuls les bolus sont touchés (les coupures de basale déclarées restent), uniquement ceux de moins de
//  20 h (fenêtre de suppression du journal) et datés APRÈS le début du pilotage par Gluciprote : une dose déclarée
//  pendant une période PDM est de l'insuline réelle, elle reste comptée après le retour à Gluciprote.
//

import Foundation

public enum DeclaredDosePolicy {
    /// Texte à montrer quand une dose déclarée n'est pas comptée.
    public static let warningText = "Cette dose n'est pas comptée : la pompe est pilotée par Gluciprote. Si tu t'es injecté au stylo, passe la pompe en mode PDM puis déclare à nouveau la dose."

    /// Identifiants (`InsulinLogEntry.id`) des bolus déclarés à retirer de Loop.
    /// - Parameters:
    ///   - pilotedByGluciprote: Gluciprote pilote une VRAIE pompe (réglage « Gluciprote », ni simulateur, ni sans pompe,
    ///     données récentes) ; faux ou dans le doute : rien à retirer.
    ///   - pilotedSince: début du pilotage actuel par Gluciprote ; nil (inconnu) : rien à retirer.
    public static func bolusesToRemoveFromLoop(entries: [InsulinLogEntry], pilotedByGluciprote: Bool,
                                               pilotedSince: Date?, now: Date) -> [String] {
        guard pilotedByGluciprote, let pilotedSince else { return [] }
        return entries.filter { entry in
            entry.kind == .bolus && entry.declared && entry.pumpProgrammed != true && entry.removedFromLoop == nil
                && entry.simulator != true
                && entry.date > pilotedSince && entry.date <= now
                && now.timeIntervalSince(entry.date) < InsulinLogRow.bolusDeletionWindow
        }.map(\.id)
    }
}
