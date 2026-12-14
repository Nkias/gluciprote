//
//  ReservoirCheck.swift
//  LoopV4Kit
//
//  L'insuline réellement partie du réservoir de la pompe correspond-elle à l'insuline comptée par Loop ?
//  Bug du 06/12/2026 : un bolus de 6,9 U a été compté 13,8 U ; le réservoir est passé de 212,9 à 206 U.
//  Règles (décision de conception) :
//  - le réservoir DESCEND quand l'insuline part ; une HAUSSE signale un changement de patch (nouveau réservoir) ;
//  - on calcule par segment entre changements : jamais de calcul à cheval, l'amorçage (purge du nouveau patch)
//    est exclu ;
//  - lecture manquante ou incohérente : nil, jamais de fausse alerte ;
//  - seuils : 1 U pour le contrôle après un bolus, 2 U pour la journée (écart strictement supérieur).
//
//  - l'insuline comptée est datée : seules les doses tombant dans une paire de lectures RETENUE (même règle
//    d'exclusion que pour le délivré) entrent dans le compté, jamais celles d'une période exclue.
//

import Foundation

public enum ReservoirCheck {
    /// Lecture du réservoir de la pompe.
    public struct Reading: Equatable, Sendable {
        public var date: Date
        public var units: Double

        public init(date: Date, units: Double) {
            self.date = date
            self.units = units
        }
    }

    /// Écart entre l'insuline comptée par Loop et celle délivrée par la pompe.
    public struct Discrepancy: Equatable, Sendable {
        public var counted: Double
        public var delivered: Double

        public init(counted: Double, delivered: Double) {
            self.counted = counted
            self.delivered = delivered
        }

        public var text: String {
            "Loop compte \(LoopActions.number(counted)) U, la pompe a délivré \(LoopActions.number(delivered)) U."
        }
    }

    /// Insuline comptée par Loop, datée (une basale est fournie en morceaux datés).
    public struct Dose: Equatable, Sendable {
        public var date: Date
        public var units: Double

        public init(date: Date, units: Double) {
            self.date = date
            self.units = units
        }
    }

    /// Écart toléré après un bolus (U).
    public static let bolusThreshold = 1.0
    /// Écart toléré sur la journée (U).
    public static let dayThreshold = 2.0

    /// Fenêtre maximale entre les deux lectures du contrôle après un bolus.
    public static let bolusWindow: TimeInterval = 60 * 60
    /// Écart maximal entre la lecture d'avant et le début du bolus.
    public static let leadTolerance: TimeInterval = 15 * 60
    /// Baisse du réservoir entre deux lectures consécutives traitée comme un changement de patch non déclaré (U).
    public static let patchDropThreshold = 30.0
    /// Dose (U) au-delà de laquelle une dose proche d'une borne peut être un bolus encore en cours.
    public static let lateDoseUnits = 0.5
    /// Durée avant une borne pendant laquelle une telle dose fait exclure la paire.
    public static let lateDoseWindow: TimeInterval = 15 * 60
    /// Pas d'arrondi des comparaisons (U).
    public static let step = 0.05

    /// Contrôle après un bolus : réservoir avant / après.
    /// `counted` : bolus compté par Loop ; `basalUnits` : basale comptée par Loop entre `before` et `after`
    /// (fournie par l'appelant). nil si la fenêtre dépasse 60 min, si `before` n'est pas dans les 15 min qui précèdent
    /// le début du bolus (ni après lui), ou si `after` précède la fin du bolus (bolus en cours).
    public static func afterBolus(counted: Double, basalUnits: Double, bolusStart: Date, bolusEnd: Date,
                                  before: Reading, after: Reading) -> Discrepancy? {
        guard valid(before), valid(after), counted.isFinite, counted >= 0, basalUnits.isFinite, basalUnits >= 0,
              after.date > before.date, bolusEnd >= bolusStart else { return nil }
        guard after.date.timeIntervalSince(before.date) <= bolusWindow else { return nil }
        guard before.date <= bolusStart, bolusStart.timeIntervalSince(before.date) <= leadTolerance else { return nil }
        guard after.date >= bolusEnd else { return nil }
        let delivered = before.units - after.units
        guard delivered >= 0 else { return nil }  // hausse : changement de patch, aucune conclusion
        guard delivered < patchDropThreshold else { return nil }
        return discrepancy(counted: counted + basalUnits, delivered: delivered, threshold: bolusThreshold)
    }

    /// Bilan de la journée : baisses du réservoir et doses comptées, paire de lectures par paire de lectures retenue.
    /// Une dose appartient à la paire (précédente, suivante] qui la contient (une dose pile sur la borne de fin y
    /// compte). Lectures à la même date : dédupliquées, on garde la plus basse. Une paire est exclue (délivré ET
    /// compté) si : changement de patch déclaré entre ses lectures, hausse du réservoir, baisse de plus de 30 U
    /// (changement non déclaré), ou si elle est suivie d'une paire exclue ou de la fin des lectures alors qu'une dose
    /// de plus de 0,5 U est datée dans les 15 min avant sa fin, ou si elle est la première ou suit une paire exclue
    /// alors qu'une telle dose est datée dans les 15 min avant son début (bolus possiblement en cours à la lecture
    /// de borne). Une baisse de plus de 30 U est exclue en silence, qu'elle soit un changement de patch (paire courte)
    /// ou un trou de lectures (paire de 2 h ou plus) : le résultat ne distingue pas les deux, jamais d'alerte.
    public static func day(readings: [Reading], counted: [Dose], patchChanges: [Date]) -> Discrepancy? {
        guard readings.count >= 2, readings.allSatisfy(valid),
              counted.allSatisfy({ $0.units.isFinite && $0.units >= 0 }) else { return nil }
        var points: [Reading] = []
        for reading in readings.sorted(by: { $0.date < $1.date }) {
            if let last = points.last, last.date == reading.date {
                points[points.count - 1].units = min(last.units, reading.units)
            } else {
                points.append(reading)
            }
        }
        guard points.count >= 2 else { return nil }
        let pairs = zip(points, points.dropFirst()).map { (previous: $0, next: $1) }
        var kept = pairs.map { pair -> Bool in
            if patchChanges.contains(where: { $0 > pair.previous.date && $0 <= pair.next.date }) { return false }
            let drop = pair.previous.units - pair.next.units
            return drop >= 0 && drop <= patchDropThreshold
        }
        let original = kept
        // Une dose de plus de 0,5 U datée dans les 15 min autour d'une borne ouverte (début de journée, ou côté d'une
        // paire exclue) peut être un bolus en cours à la lecture : la paire entière est exclue.
        func lateDose(from start: Date, to end: Date) -> Bool {
            counted.contains { $0.units > lateDoseUnits && $0.date > start && $0.date <= end }
        }
        for index in pairs.indices where original[index] {
            let startOpen = index == 0 || !original[index - 1]
            let endOpen = index == pairs.count - 1 || !original[index + 1]
            let pair = pairs[index]
            if startOpen, lateDose(from: pair.previous.date.addingTimeInterval(-lateDoseWindow), to: pair.previous.date) {
                kept[index] = false
            }
            if endOpen, lateDose(from: pair.next.date.addingTimeInterval(-lateDoseWindow), to: pair.next.date) {
                kept[index] = false
            }
        }
        var delivered = 0.0
        var countedUnits = 0.0
        var used = 0
        for (index, pair) in pairs.enumerated() where kept[index] {
            delivered += pair.previous.units - pair.next.units
            countedUnits += counted.filter { $0.date > pair.previous.date && $0.date <= pair.next.date }
                .reduce(0) { $0 + $1.units }
            used += 1
        }
        guard used > 0 else { return nil }
        return discrepancy(counted: countedUnits, delivered: delivered, threshold: dayThreshold)
    }

    private static func valid(_ reading: Reading) -> Bool {
        reading.units.isFinite && reading.units >= 0
    }

    private static func discrepancy(counted: Double, delivered: Double, threshold: Double) -> Discrepancy? {
        // Comparaison en pas de 0,05 U (entiers) : 7,9 - 6,9 vaut exactement 1 U, jamais 1,0000000000000009.
        let gap = abs((counted / step).rounded() - (delivered / step).rounded())
        return gap > (threshold / step).rounded() ? Discrepancy(counted: counted, delivered: delivered) : nil
    }
}
