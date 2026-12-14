import Foundation

// Vie d'un patch (de son premier enregistrement au dernier lu) : sert à ne comparer une dose de Loop qu'avec
// l'historique du patch qui était en place à ce moment (spec v99 point 24). Pur : rien n'est envoyé à la pompe.

public struct PumpPatchLife: Equatable, Sendable {
    public var patchId: Int
    /// Premier événement lu (activation, ou premier bolus ou segment de basale), heure de l'iPhone.
    public var start: Date
    /// Fin du dernier événement lu, heure de l'iPhone.
    public var lastEvent: Date

    public init(patchId: Int, start: Date, lastEvent: Date) {
        self.patchId = patchId
        self.start = start
        self.lastEvent = lastEvent
    }
}

public enum PumpPatchLives {
    /// Marge avant le premier enregistrement lu : une dose lancée juste avant reste attribuée à ce patch.
    public static let startTolerance: TimeInterval = 300

    /// Vies des patchs, triées par début. Un patch sans bolus ni segment de basale n'a pas de vie connue.
    public static func lives(of records: [PumpRecord], shift: TimeInterval) -> [PumpPatchLife] {
        var byPatch: [Int: PumpPatchLife] = [:]
        for record in records {
            var starts: [Date] = [], ends: [Date] = []
            if let bolus = record.bolus {
                starts.append(bolus.start)
                ends.append(bolus.start.addingTimeInterval(max(0, bolus.extendedMinutes) * 60))
            }
            if let basal = record.basal {
                starts.append(basal.start)
                ends.append(basal.end)
            }
            guard let first = starts.min(), let last = ends.max() else { continue }
            let start = first.addingTimeInterval(-shift), end = last.addingTimeInterval(-shift)
            if var life = byPatch[record.patchId] {
                life.start = min(life.start, start)
                life.lastEvent = max(life.lastEvent, end)
                byPatch[record.patchId] = life
            } else {
                byPatch[record.patchId] = PumpPatchLife(patchId: record.patchId, start: start, lastEvent: end)
            }
        }
        return byPatch.values.sorted { ($0.start, $0.patchId) < ($1.start, $1.patchId) }
    }

    /// Vrai si une dose de Loop (début, fin) peut être jugée absente de l'historique : elle date de la vie d'un
    /// patch lu, et, pour un patch déjà remplacé, avant la fin de ce qui en a été lu (lecture parfois incomplète).
    /// Sans aucune vie connue, rien ne permet d'écarter la dose : elle reste jugée (comportement d'origine).
    public static func isJudgeable(start: Date, end: Date, lives: [PumpPatchLife]) -> Bool {
        guard !lives.isEmpty else { return true }
        guard let life = lives.last(where: { $0.start.addingTimeInterval(-startTolerance) <= start }) else { return false }
        if life.patchId == lives.last?.patchId { return true }
        return end <= life.lastEvent
    }
}
