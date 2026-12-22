// Diagnostic du débrief : valeurs mesurées et seuils (sorti de DebriefDiagnostics.swift).
import Foundation

extension DebriefDiagnostics {
    /// Effet d'une correction sur le rejeu. « Aucun effet » seulement s'il est mesuré : deux temps dans la cible
    /// identiques ne le prouvent pas (une dose peut changer sans faire franchir 70 ou 180).
    public static func replayEffect(_ h: SettingsVersionRecord) -> (noEffect: Bool, text: String) {
        if let changed = h.changedLoops {
            guard changed > 0 else {
                return (true, "AUCUN EFFET : aucune dose du fantôme ne change au rejeu, le temps dans la cible est "
                        + "identique par construction")
            }
            return (false, "\(changed) boucle\(changed > 1 ? "s" : "") modifiée\(changed > 1 ? "s" : "") au rejeu"
                    + (h.extraGhostUnits.map { ", insuline du fantôme \($0 >= 0 ? "+" : "")\(MealReview.number($0)) U" } ?? ""))
        }
        guard h.currentTimeInRange != nil || h.candidateTimeInRange != nil else {
            return (false, "pas de rejeu (refusée avant, ou retour arrière) : effet non évalué")
        }
        return (false, "effet non mesuré (correction enregistrée avant cette mesure)"
                + (h.currentTimeInRange == h.candidateTimeInRange
                   ? " ; temps dans la cible identique avant/après, ce qui ne prouve pas l'absence d'effet" : ""))
    }

    /// Raison d'une détection qui n'a rien ouvert, d'après les boucles d'une fenêtre.
    static func explain(_ traces: [LoopTrace], best: LoopTrace?) -> String {
        if let blocked = traces.first(where: { $0.confirmed && !$0.locks.isEmpty && $0.manualBreakfast == nil }) {
            return "montée confirmée à \(blocked.time) (pente \(slope(blocked.slope15)) ≥ seuil "
                + "\(slope(blocked.threshold)) mg/dL/min), mais verrou \(blocked.locks.joined(separator: ", ")) "
                + "actif : aucun épisode de repas ne s'ouvre sous verrou"
        }
        if let ongoing = traces.first(where: { $0.result == "épisode de repas déjà en cours" }) {
            return "épisode de repas déjà en cours à \(ongoing.time) (repas précédent)"
        }
        guard let best, let value = best.slope15 else {
            return "pente incalculable (pas assez de mesures sur 15 min) : rien ne pouvait être repéré"
        }
        let locks = best.locks.isEmpty ? "" : " ; verrous actifs à cette boucle : \(best.locks.joined(separator: ", "))"
        if let manual = best.manualBreakfast {
            return "détection désactivée : petit-déjeuner manuel (\(manual)) ; pente max \(slope(value)) mg/dL/min à "
                + best.time + locks
        }
        if !best.evaluated { return best.result }
        let window = best.inUsualWindow ? "dans la fenêtre habituelle (riseSlopeInWindow)" : "hors fenêtre habituelle (riseSlope)"
        if value < best.threshold {
            return "pente max \(slope(value)) mg/dL/min à \(best.time), sous le seuil \(slope(best.threshold)) " + window + locks
        }
        return "pente max \(slope(value)) mg/dL/min à \(best.time) " + window + " : " + best.result
    }

    /// Valeur mesurée (nombre si possible, texte), seuil d'un verrou à une boucle, et si la valeur est connue.
    static func measure(_ lock: SafetyLock, decision d: GhostDecision, input: GhostInput?,
                        series: [GlucosePoint]) -> (value: Double?, text: String, threshold: String, documented: Bool) {
        func n(_ v: Double) -> String { MealReview.number(v) }
        let missing = "valeur non enregistrée (entrée de la boucle absente)"
        let now = d.date
        let past = (input?.glucose ?? series).filter { $0.date <= now && $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        switch lock {
        case .lowGlucose:
            let threshold = "< \(n(SafetyLocks.lowGlucoseLimit)) mg/dL"
            guard let g = (input == nil ? nil : past.last?.mgdl) ?? d.glucose else { return (nil, missing, threshold, false) }
            return (g, "glycémie \(n(g)) mg/dL", threshold, true)
        case .lowPrediction:
            let threshold = "< \(n(SafetyLocks.lowPredictionLimit)) mg/dL sur 3 h"
            guard let input else { return (nil, missing, threshold, false) }
            let horizon = now.addingTimeInterval(3 * 3600)
            let loop = input.predicted.filter { $0.date > now && $0.date <= horizon }.map(\.mgdl).min()
            let custom = input.customPredicted.flatMap { ForecastGuard.minimum($0, now: now, hours: 3) }
            let minimum = ([loop, custom].compactMap { $0 }).min()
            return (minimum, "minimum prévu " + (minimum.map { n($0) } ?? "?") + " mg/dL (Loop " + (loop.map { n($0) } ?? "—")
                    + ", Gluciprote " + (custom.map { n($0) } ?? "—") + ")", threshold, true)
        case .falling:
            let threshold = "< \(n(SafetyLocks.fallingLimit)) mg/dL/min sur 15 min"
            guard input != nil, let slope = SafetyLocks.glucoseSlope(past, over: 15, at: now) else {
                return (nil, missing, threshold, false)
            }
            return (slope, "pente \(n(slope)) mg/dL/min", threshold, true)
        case .highIOB:
            let iob = d.insulinOnBoard
            return (iob.isFinite ? iob : nil, iob.isFinite ? "insuline active \(n(iob)) U" : "insuline active inconnue",
                    "> \(n(SafetyLocks.highIOBLimit)) U", true)
        case .staleGlucose:
            let threshold = "> \(n(SafetyLocks.staleMinutes)) min"
            guard input != nil else { return (nil, missing, threshold, false) }
            guard let last = past.last else { return (nil, "aucune mesure", threshold, true) }
            let age = now.timeIntervalSince(last.date) / 60
            return (age, "dernière mesure il y a \(n(age)) min", threshold, true)
        case .unreliableSensor:
            let threshold = "mesure non fiable, saut > \(n(SafetyLocks.sensorJump)) mg/dL en 7 min au plus ou donnée non finie"
            guard let input else {
                return (nil, "valeur non enregistrée (entrée absente ; une donnée non finie empêche son enregistrement)",
                        threshold, false)
            }
            var causes: [String] = []
            if !input.sensorReliable { causes.append("mesure non fiable (saisie, LO/HI ou session)") }
            if SafetyLocks.hasJump(past, at: now) { causes.append("saut de plus de \(n(SafetyLocks.sensorJump)) mg/dL") }
            if SafetyLocks.hasNonFiniteData(input) { causes.append("donnée non finie") }
            return (nil, causes.isEmpty ? "cause non retrouvée" : causes.joined(separator: ", "), threshold, true)
        case .pumpUncertain:
            let threshold = "injoignable, bolus en cours, ou réservoir inconnu ou < \(n(SafetyLocks.reservoirLimit)) U"
            guard let input else { return (nil, missing, threshold, false) }
            let simulated = (input.notes ?? []).contains { $0.contains("pompe simulée") }
            var parts: [String] = []
            if !input.pumpReachable { parts.append("pompe injoignable") }
            if input.bolusInProgress {
                if let units = input.bolusInProgressUnits, let start = input.bolusInProgressStart {
                    parts.append(BolusInProgress.text(units: units, start: start, timeZone: input.timeZone))
                } else { parts.append("bolus en cours") }
            }
            if let r = input.reservoir, r.isFinite { if r < SafetyLocks.reservoirLimit { parts.append("réservoir \(n(r)) U") } }
            else { parts.append("réservoir inconnu (aucune lecture de moins d'1 h)") }
            parts.append(simulated ? "pompe simulée" : "pompe non simulée : vraie pompe déclarée dans Loop")
            return (nil, parts.joined(separator: ", "), threshold, true)
        case .activity:
            return (nil, input == nil ? missing : "préréglage Activité en cours", "préréglage Activité actif", input != nil)
        case .night:
            return (nil, "heure locale dans la nuit", "de 0 h à 6 h", true)
        case .alcohol:
            return (nil, "verrou supprimé le 05/12/2026", "aucun", input != nil)
        }
    }

    /// Pente ou seuil au centième (1,29 sous le seuil 1,3 ne doit pas s'afficher « 1,3 sous le seuil 1,3 »).
    static func slope(_ v: Double?) -> String { DailyDebrief.exact(DebriefExport.r(v)) }

    static func lockOrder(_ code: String) -> Int {
        SafetyLock.allCases.firstIndex { $0.rawValue == code } ?? Int.max
    }

    static func timeFormatter(_ tz: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = tz
        f.dateFormat = "HH:mm"
        return f
    }
}
