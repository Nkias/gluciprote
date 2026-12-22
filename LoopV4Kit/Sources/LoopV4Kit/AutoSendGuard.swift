//
//  AutoSendGuard.swift
//  LoopV4Kit
//
//  Envois automatiques de la boucle fermée : relecture de dernière seconde et réservation atomique.
//  Logique pure : rien ici ne parle à la pompe. Aucun verrou n'est assoupli, ce fichier n'en fait qu'ajouter.
//

import Foundation

public enum AutoSendRecheck {
    /// Relecture juste avant d'envoyer (l'envoi est différé sur le fil principal, la situation a pu changer).
    /// nil : on peut envoyer ; sinon la raison pour laquelle rien ne part.
    /// - Parameters:
    ///   - isCorrection: faux pour une partie de repas automatique (ses règles de nuit sont les siennes).
    ///   - pumpPiloted: Loop pilote une vraie pompe (Gluciprote aux commandes), pas le PDM ni un simulateur.
    ///   - glucoseAge: âge de la dernière glycémie ; nil : inconnu.
    ///   - plannedUserDose: envoi d'un bolus duo ou carré, décidé avec Face ID : il part dans tous les modes (V103).
    public static func refusal(mode: LoopMode, isCorrection: Bool, pumpPiloted: Bool, glucoseAge: TimeInterval?,
                               now: Date, timeZone: TimeZone, userDecision: Bool = false,
                               plannedUserDose: Bool = false) -> ClosedCorrectionPolicy.Withheld? {
        if !plannedUserDose, isCorrection ? mode != .closed : mode == .open { return .modeChanged }
        if !pumpPiloted { return .notPiloted }
        guard isCorrection else { return nil }
        // Point 60 : la nuit ne bloque que ce qui part seul.
        if !userDecision, NightWindow.contains(now, timeZone: timeZone) { return .night }
        if !SensorGuard.allowsAutomaticBolus(glucoseAge: glucoseAge) { return .sensorStale }
        return nil
    }
}

/// Réservation unique, partagée par TOUS les envois automatiques (corrections et parties de repas) : vérifier qu'aucun
/// envoi n'est en cours et réserver se font dans la même section verrouillée. Chaque réservation a un propriétaire
/// (jeton) : seul son détenteur peut la libérer, et un envoi dont la réservation a expiré ne peut plus partir.
/// Le délai de sécurité est mesuré avec l'horloge MONOTONE (`systemUptime`), jamais avec `Date` : une horloge murale
/// qui recule ne libère rien.
public final class AutoSendReservation: @unchecked Sendable {
    public static let shared = AutoSendReservation()
    public static let timeout: TimeInterval = 5 * 60

    private let lock = NSLock()
    private var holder: (token: UUID, since: TimeInterval)?

    public init() {}

    /// Un jeton : réservée pour l'appelant. nil : un autre envoi est en cours, rien ne doit partir.
    public func acquire(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> UUID? {
        lock.withLock {
            if let holder, uptime - holder.since < Self.timeout, uptime >= holder.since { return nil }
            let token = UUID()
            holder = (token, uptime)
            return token
        }
    }

    /// Libère seulement si `token` est le détenteur actuel (le `finish` d'un envoi expiré ne libère pas celui d'un autre).
    public func release(_ token: UUID) {
        lock.withLock { if holder?.token == token { holder = nil } }
    }

    /// `token` détient-il encore la réservation (non expirée) ?
    public func holds(_ token: UUID, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.withLock {
            guard let holder, holder.token == token else { return false }
            return uptime >= holder.since && uptime - holder.since < Self.timeout
        }
    }

    public func isHeld(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.withLock {
            guard let holder else { return false }
            return uptime >= holder.since && uptime - holder.since < Self.timeout
        }
    }
}

public extension AutoSendRecheck {
    /// Dernier contrôle, à appeler dans le tout dernier rappel, immédiatement avant l'envoi à la pompe, sans saut asynchrone
    /// entre les deux : réservation encore détenue, puis `refusal`. nil : l'envoi peut partir.
    static func lastMoment(reservation: AutoSendReservation, token: UUID, mode: LoopMode, isCorrection: Bool,
                           pumpPiloted: Bool, glucoseAge: TimeInterval?, now: Date, timeZone: TimeZone, userDecision: Bool = false,
                           plannedUserDose: Bool = false,
                           uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> ClosedCorrectionPolicy.Withheld? {
        guard reservation.holds(token, uptime: uptime) else { return .reservationExpired }
        return refusal(mode: mode, isCorrection: isCorrection, pumpPiloted: pumpPiloted, glucoseAge: glucoseAge,
                       now: now, timeZone: timeZone, userDecision: userDecision, plannedUserDose: plannedUserDose)
    }
}
