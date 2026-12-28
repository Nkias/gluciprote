import Foundation

// Comparaison pure entre ce que Loop croit avoir délivré et l'historique de la pompe (spec v98 1.6).
// Aucune insuline n'est envoyée ici : le résultat ne sert qu'à corriger le journal de Loop.

/// Une dose du journal de Loop, sous une forme neutre.
public struct LoopDoseFact: Equatable, Sendable {
    public enum Kind: Sendable { case bolus, basal, tempBasal, suspend }

    public var id: String
    public var kind: Kind
    public var start: Date
    public var end: Date
    public var units: Double?
    public var rate: Double?
    public var automatic: Bool
    /// Saisie à la main (PDM, stylo) : jamais envoyée à la pompe par Loop, jamais comparée.
    public var manual: Bool
    /// Ligne ajoutée par une correction précédente de la vérification : jamais comparée.
    public var isPumpCorrection: Bool

    public init(id: String, kind: Kind, start: Date, end: Date, units: Double?, rate: Double?, automatic: Bool,
                manual: Bool, isPumpCorrection: Bool) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.units = units
        self.rate = rate
        self.automatic = automatic
        self.manual = manual
        self.isPumpCorrection = isPumpCorrection
    }
}

public struct PumpCheckDiscrepancy: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case bolus, basal, basalStopped }
    public enum Direction: String, Codable, Sendable { case more, less }

    public var id: String
    public var kind: Kind
    public var direction: Direction
    public var start: Date
    public var end: Date?
    public var loopUnits: Double
    public var pumpUnits: Double
    public var programmedUnits: Double?
    public var loopDoseID: String?
    public var patchId: Int
    public var sequence: Int?
    public var ambiguousMatch: Bool?
    /// Basale en moins expliquée par un bolus livré pendant le segment : la pompe suspend la basale le temps du bolus.
    public var pausedByBolus: Bool?
    /// L'identifiant seul ne permet pas de reprendre une ancienne correction.
    public func sameEvidence(as other: Self) -> Bool {
        guard kind == .bolus, other.kind == .bolus, id == other.id, !blocksCorrection, !other.blocksCorrection,
              direction == other.direction, loopDoseID == other.loopDoseID, patchId == other.patchId,
              let sequence, sequence == other.sequence, programmedUnits == other.programmedUnits,
              pumpUnits == other.pumpUnits, loopUnits == other.loopUnits else { return false }
        return abs(start.timeIntervalSince(other.start)) < PumpCheck.matchWindow
    }
    public var blocksCorrection: Bool { hasNoBolusRecord || ambiguousMatch == true }

    public init(id: String, kind: Kind, direction: Direction, start: Date, end: Date? = nil, loopUnits: Double,
                pumpUnits: Double, programmedUnits: Double? = nil, loopDoseID: String? = nil, patchId: Int,
                sequence: Int? = nil) {
        self.id = id
        self.kind = kind
        self.direction = direction
        self.start = start
        self.end = end
        self.loopUnits = loopUnits
        self.pumpUnits = pumpUnits
        self.programmedUnits = programmedUnits
        self.loopDoseID = loopDoseID
        self.patchId = patchId
        self.sequence = sequence
    }

    /// Ce que la pompe a délivré moins ce que Loop croyait.
    /// Valeur interne de rapprochement, sans ligne de pompe correspondante.
    public var hasNoBolusRecord: Bool {
        guard let dose = loopDoseID else { return false }
        return kind == .bolus && direction == .less && sequence == nil && programmedUnits == nil
            && pumpUnits == 0 && id == "loop-" + dose
    }

    public var delta: Double { pumpUnits - loopUnits }
}

public struct PumpCheckResult: Equatable, Sendable {
    public func confirmsCurrentBolus(_ prior: PumpCheckDiscrepancy) -> Bool {
        let readings = discrepancies.filter { $0.id == prior.id }
        return !clockSkewed && readings.count == 1 && prior.sameEvidence(as: readings[0])
    }
    public var discrepancies: [PumpCheckDiscrepancy]
    /// Identifiants des doses de Loop confirmées par la pompe.
    public var concordant: [String]
    // Preuves avant dédoublonnage des identifiants. Le résultat de comparaison reste inchangé.
    struct Match: Equatable, Sendable {
        let dose: LoopDoseFact
        let readAt: Date
    }
    var evidence: [String: Match] = [:]
    public var matchedPatches: Set<Int>
    public var clockOffset: Double?
    public var clockSkewed: Bool

    public init(discrepancies: [PumpCheckDiscrepancy], concordant: [String], matchedPatches: Set<Int>,
                clockOffset: Double?, clockSkewed: Bool) {
        self.discrepancies = discrepancies
        self.concordant = concordant
        self.matchedPatches = matchedPatches
        self.clockOffset = clockOffset
        self.clockSkewed = clockSkewed
    }
}

public enum PumpCheck {
    public static let threshold = 0.1
    public static let matchWindow: TimeInterval = 120
    public static let clockTolerance: TimeInterval = 120
    public static let basalCoverage = 0.95

    private static let epsilon = 1e-9
    /// Vitesse de livraison d'un bolus par la Medtrum, mesurée : environ 1,5 U par minute.
    static let bolusUnitsPerSecond = 1.5 / 60
    /// La pompe compte la basale par pas de 0,05 U : un pas peut manquer à chaque bout du segment.
    static let basalRounding = 0.1
    /// En dessous de 20 s de pause (0,5 U), le bolus n'explique rien : l'arrondi seul masquerait un vrai manque.
    static let shortestPause: TimeInterval = 20

    /// Vrai si la basale manquante tient dans la durée des bolus livrés pendant le segment, plus l'arrondi de la pompe.
    /// Sans bolus pendant le segment, ou au-delà de cette quantité, l'écart reste à signaler.
    static func pausedByBolus(_ record: PumpRecord, believed: Double, records: [PumpRecord]) -> Bool {
        guard let basal = record.basal, believed.isFinite, basal.delivered.isFinite, basal.rate.isFinite else { return false }
        let span = basal.end.timeIntervalSince(basal.start)
        guard span > 0 else { return false }
        // Même horloge des deux côtés (celle de la pompe) : aucun décalage à appliquer.
        let paused = merged(records.compactMap { other -> (Date, Date)? in
            guard other.patchId == record.patchId, let bolus = other.bolus else { return nil }
            let units = bolus.delivered + bolus.extendedDelivered
            guard units.isFinite, units > 0 else { return nil }
            return (bolus.start, bolus.start.addingTimeInterval(bolus.delivered / bolusUnitsPerSecond))
        })
        let seconds = overlap((basal.start, basal.end), with: paused)
        guard seconds >= shortestPause - epsilon else { return false }
        // Débit de la pompe elle-même : un débit que Loop croit plus haut n'élargit pas la tolérance.
        let rate = basal.rate > 0 ? basal.rate : believed / span * 3600
        return believed - basal.delivered <= rate * seconds / 3600 + basalRounding + epsilon
    }

    public static func compare(records: [PumpRecord], doses: [LoopDoseFact], coveredUntil: Date, recordsSince: Date? = nil) -> PumpCheckResult {
        let ordered = records.sorted { ($0.patchId, $0.sequence) < ($1.patchId, $1.sequence) }
        // Décalage de l'horloge : la lecture la plus récente qui le connaît.
        let offset = ordered.filter { $0.clockOffset != nil }.max { $0.readAt < $1.readAt }?.clockOffset
        let shift = offset ?? 0
        let skewed = abs(shift) > clockTolerance + epsilon
        let fallbackPatch = ordered.last?.patchId ?? 0

        var discrepancies: [PumpCheckDiscrepancy] = []
        var concordant: [String] = []
        var matchedPatches = Set<Int>()

        // MARK: Bolus

        let loopBoluses = doses.filter { $0.kind == .bolus && !$0.manual && !$0.isPumpCorrection }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        let pumpBoluses: [(record: PumpRecord, bolus: PumpBolus, start: Date)] = ordered.compactMap { record in
            guard let bolus = record.bolus else { return nil }
            return (record, bolus, bolus.start.addingTimeInterval(-shift))
        }

        // Appariement un à un, les paires les plus proches d'abord.
        var pairs: [(pump: Int, loop: Int, gap: TimeInterval)] = []
        for (p, pump) in pumpBoluses.enumerated() {
            for (l, loop) in loopBoluses.enumerated() {
                let gap = abs(pump.start.timeIntervalSince(loop.start))
                if gap < matchWindow { pairs.append((p, l, gap)) }
            }
        }
        pairs.sort { ($0.gap, $0.pump, $0.loop) < ($1.gap, $1.pump, $1.loop) }
        var pumpTaken = Set<Int>(), loopTaken = Set<Int>()
        var matched: [(pump: Int, loop: Int)] = []
        for pair in pairs where !pumpTaken.contains(pair.pump) && !loopTaken.contains(pair.loop) {
            pumpTaken.insert(pair.pump)
            loopTaken.insert(pair.loop)
            matched.append((pair.pump, pair.loop))
        }

        var evidence: [String: PumpCheckResult.Match] = [:]
        let byPump = Dictionary(grouping: pairs, by: { $0.pump })
        let byLoop = Dictionary(grouping: pairs, by: { $0.loop })
        let ids = Dictionary(grouping: loopBoluses, by: { $0.id })
        // Une ligne susceptible de correspondre à plusieurs doses n'autorise aucune correction.
        func nearStart(_ time: Date) -> Bool {
            recordsSince.map { time.timeIntervalSince($0) < matchWindow } ?? false
        }
        for (p, l) in matched {
            let pump = pumpBoluses[p], loop = loopBoluses[l]
            let delivered = pump.bolus.delivered + pump.bolus.extendedDelivered
            let programmed = pump.bolus.programmed + pump.bolus.extendedProgrammed
            let loopUnits = loop.units ?? 0
            let delta = delivered - loopUnits
            let ambiguous = byPump[p]?.count != 1 || byLoop[l]?.count != 1 || ids[loop.id]?.count != 1
            if abs(delta) >= threshold - epsilon {
                discrepancies.append(PumpCheckDiscrepancy(
                    id: recordID(pump.record), kind: .bolus, direction: delta > 0 ? .more : .less, start: pump.start,
                    loopUnits: loopUnits, pumpUnits: delivered, programmedUnits: programmed, loopDoseID: loop.id,
                    patchId: pump.record.patchId, sequence: pump.record.sequence))
                if ambiguous || nearStart(pump.start) {
                    discrepancies[discrepancies.count-1].ambiguousMatch = true
                }
            } else if !ambiguous {
                concordant.append(loop.id)
                if !skewed, let offset, offset.isFinite, let measured = pump.record.clockOffset,
                   abs(measured - offset) < epsilon, byPump[p]?.count == 1, byLoop[l]?.count == 1,
                   ids[loop.id]?.count == 1, loopUnits.isFinite, loopUnits > 0, abs(delta) < epsilon {
                    evidence[loop.id] = .init(dose: loop, readAt: pump.record.readAt)
                }
                matchedPatches.insert(pump.record.patchId)
            }
        }
        for (p, pump) in pumpBoluses.enumerated() where !pumpTaken.contains(p) {
            let delivered = pump.bolus.delivered + pump.bolus.extendedDelivered
            guard delivered >= threshold - epsilon else { continue }
            discrepancies.append(PumpCheckDiscrepancy(
                id: recordID(pump.record), kind: .bolus, direction: .more, start: pump.start, loopUnits: 0,
                pumpUnits: delivered, programmedUnits: pump.bolus.programmed + pump.bolus.extendedProgrammed,
                patchId: pump.record.patchId, sequence: pump.record.sequence))
            if byPump[p] != nil || nearStart(pump.start) {
                discrepancies[discrepancies.count-1].ambiguousMatch = true
            }
        }
        let lives = PumpPatchLives.lives(of: ordered, shift: shift)
        for (l, loop) in loopBoluses.enumerated() where !loopTaken.contains(l) {
            // La lecture est tronquée au bord gauche. Un événement de pompe potentiellement
            // appariable peut être sorti de la fenêtre avant la dose de Loop.
            if let since = recordsSince, loop.start.timeIntervalSince(since) < max(0, matchWindow - shift) {
                continue
            }
            // Bolus encore en cours, ou pas encore couvert par l'historique : pas de jugement.
            guard loop.end <= coveredUntil, let units = loop.units, units >= threshold - epsilon else { continue }
            // Dose d'un autre patch que ceux lus (ou après la fin de leur lecture) : pas de jugement.
            guard PumpPatchLives.isJudgeable(start: loop.start, end: loop.end, lives: lives) else { continue }
            discrepancies.append(PumpCheckDiscrepancy(
                id: "loop-\(loop.id)", kind: .bolus, direction: .less, start: loop.start, loopUnits: units,
                pumpUnits: 0, programmedUnits: nil, loopDoseID: loop.id, patchId: fallbackPatch))
        }

        // MARK: Basale

        let basalDoses = doses.filter { ($0.kind == .basal || $0.kind == .tempBasal) && !$0.manual && !$0.isPumpCorrection }
        let suspends = merged(doses.filter { $0.kind == .suspend && !$0.manual && !$0.isPumpCorrection }
            .map { ($0.start, $0.end) })
        let allBasal = merged(basalDoses.map { ($0.start, $0.end) } + suspends)

        struct Segment { var record: PumpRecord; var basal: PumpBasalSegment; var start: Date; var end: Date }
        let segments: [Segment] = ordered.compactMap { record in
            guard let basal = record.basal else { return nil }
            return Segment(record: record, basal: basal, start: basal.start.addingTimeInterval(-shift),
                           end: basal.end.addingTimeInterval(-shift))
        }

        for segment in segments where segment.end <= coveredUntil && segment.end > segment.start {
            let span = segment.end.timeIntervalSince(segment.start)
            let covered = overlap((segment.start, segment.end), with: allBasal)
            guard covered / span >= basalCoverage - epsilon else { continue }
            let believed = believedUnits(basalDoses, suspends: suspends, from: segment.start, to: segment.end)
            let delta = segment.basal.delivered - believed
            if abs(delta) >= threshold - epsilon {
                discrepancies.append(PumpCheckDiscrepancy(
                    id: recordID(segment.record), kind: .basal, direction: delta > 0 ? .more : .less,
                    start: segment.start, end: segment.end, loopUnits: believed, pumpUnits: segment.basal.delivered,
                    patchId: segment.record.patchId, sequence: segment.record.sequence))
                if delta < 0, pausedByBolus(segment.record, believed: believed, records: ordered) {
                    discrepancies[discrepancies.count - 1].pausedByBolus = true
                }
            } else {
                matchedPatches.insert(segment.record.patchId)
                for dose in basalDoses where dose.end > segment.start && dose.start < segment.end
                    && !concordant.contains(dose.id) {
                    concordant.append(dose.id)
                }
            }
        }

        // Arrêt inconnu : un trou entre deux segments de numéros consécutifs, après une fin par arrêt de la pompe.
        for (first, second) in zip(segments, segments.dropFirst())
        where first.record.patchId == second.record.patchId && second.record.sequence == first.record.sequence + 1
            && first.basal.endedByPumpStop && second.start > first.end {
            let gapStart = first.end, gapEnd = second.start
            let span = gapEnd.timeIntervalSince(gapStart)
            guard span > 0, gapEnd <= coveredUntil else { continue }
            let known = overlap((gapStart, gapEnd), with: suspends) / span
            guard known < basalCoverage - epsilon else { continue }
            let covered = overlap((gapStart, gapEnd), with: allBasal) / span
            guard covered >= basalCoverage - epsilon else { continue }
            let believed = believedUnits(basalDoses, suspends: suspends, from: gapStart, to: gapEnd)
            guard believed >= threshold - epsilon else { continue }
            discrepancies.append(PumpCheckDiscrepancy(
                id: "\(recordID(first.record))-stop", kind: .basalStopped, direction: .less, start: gapStart,
                end: gapEnd, loopUnits: believed, pumpUnits: 0, patchId: first.record.patchId,
                sequence: first.record.sequence))
        }

        discrepancies.sort { ($0.start, $0.id) < ($1.start, $1.id) }
        var seen = Set<String>()
        let unique = concordant.filter { seen.insert($0).inserted }
        var result = PumpCheckResult(discrepancies: discrepancies, concordant: unique, matchedPatches: matchedPatches,
                               clockOffset: offset, clockSkewed: skewed)
        result.evidence = evidence
        return result
    }

    // MARK: - Outils

    private static func recordID(_ record: PumpRecord) -> String { "p\(record.patchId)-s\(record.sequence)" }

    /// Intervalles fusionnés, disjoints, triés.
    private static func merged(_ intervals: [(Date, Date)]) -> [(Date, Date)] {
        var result: [(Date, Date)] = []
        for interval in intervals.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = result.last, interval.0 <= last.1 {
                result[result.count - 1].1 = max(last.1, interval.1)
            } else {
                result.append(interval)
            }
        }
        return result
    }

    /// Durée (s) de l'intersection d'un intervalle avec une liste d'intervalles disjoints.
    private static func overlap(_ interval: (Date, Date), with list: [(Date, Date)]) -> TimeInterval {
        list.reduce(0) { total, other in
            let low = max(interval.0, other.0), high = min(interval.1, other.1)
            return total + max(0, high.timeIntervalSince(low))
        }
    }

    /// Unités que Loop croyait délivrées sur l'intervalle : débit × temps, suspension = 0.
    private static func believedUnits(_ basalDoses: [LoopDoseFact], suspends: [(Date, Date)], from: Date,
                                      to: Date) -> Double {
        basalDoses.reduce(0) { total, dose in
            let low = max(from, dose.start), high = min(to, dose.end)
            guard high > low else { return total }
            let seconds = high.timeIntervalSince(low) - overlap((low, high), with: suspends)
            guard seconds > 0 else { return total }
            if let rate = dose.rate { return total + rate * seconds / 3600 }
            if let units = dose.units, dose.end > dose.start {
                return total + units * seconds / dose.end.timeIntervalSince(dose.start)
            }
            return total
        }
    }
}
