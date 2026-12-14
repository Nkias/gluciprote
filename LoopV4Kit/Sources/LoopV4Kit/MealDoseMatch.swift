//
//  MealDoseMatch.swift
//  LoopV4Kit
//
//  La dose d'un repas saisi dans Gluciprote est-elle déjà dans le journal d'insuline de Loop ?
//  Bug du 06/12/2026 : bolus de 6,9 U encore en cours (2,2 U passées) ; la dose délivrée ne valait pas 6,9 U, elle
//  n'a pas été reconnue, et une seconde dose de 6,9 U a été notée à la main. Loop comptait 13,8 U, l'insuline
//  active était doublée (fausse alerte d'hypo, basale coupée, corrections bloquées). Même motif depuis le 29/11.
//  Règles (décision de conception : « Je veux plus que ce genre d'erreur arrive ») :
//  - pompe en plein bolus : on ATTEND, rien n'est noté (la reprise suivante recommence) ;
//  - un bolus qui commence à 5 min ou moins de l'heure du repas et dont la dose PROGRAMMÉE vaut la dose du repas
//    est la dose du repas, même interrompu (jamais sur la seule dose délivrée : un bolus de 10 U interrompu à 6,9 U
//    n'est pas un repas de 6,9 U, sa dose serait oubliée) ;
//  - sinon seulement, la dose manque et elle est notée.
//

import Foundation

public enum MealDoseMatch {
    /// Bolus du journal de Loop.
    public struct Bolus: Equatable, Sendable {
        public var start: Date
        /// Dose programmée.
        public var programmed: Double
        /// Dose délivrée ; nil : inconnue (bolus en cours ou pompe sans compte rendu).
        public var delivered: Double?

        public init(start: Date, programmed: Double, delivered: Double?) {
            self.start = start
            self.programmed = programmed
            self.delivered = delivered
        }
    }

    public enum Decision: Equatable, Sendable {
        /// La dose est déjà dans Loop : rien à noter.
        case alreadyThere
        /// Bolus en cours sur la pompe : ne rien noter maintenant, réessayer plus tard.
        case wait
        /// Aucune dose correspondante : la noter.
        case missing
    }

    /// Écart maximal entre l'heure du repas et le début du bolus.
    public static let window: TimeInterval = 5 * 60
    /// Écart toléré sur la dose (arrondi de la pompe).
    public static let tolerance = 0.05

    public static func decide(units: Double, mealDate: Date, boluses: [Bolus], bolusInProgress: Bool) -> Decision {
        if bolusInProgress { return .wait }
        let found = boluses.contains { bolus in
            guard abs(bolus.start.timeIntervalSince(mealDate)) <= window else { return false }
            return abs(bolus.programmed - units) < tolerance
        }
        return found ? .alreadyThere : .missing
    }
}
