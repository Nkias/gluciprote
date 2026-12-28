import Foundation

// V106 (lot Q, Q11 et Q13) : quand revenir sur un changement de réglage et vers quelle valeur.
// Fonctions pures. La surveillance porte sur les 7 jours qui suivent le changement.

public enum SettingsRollbackPolicy {
    public static let observation: TimeInterval = 7 * 86400
    public static let severeLow = 54.0
    public static let low = DailyDebrief.low
    public static let lowEpisodesLimit = 3
    /// 15 minutes, à 30 s près (mesures du capteur décalées de quelques secondes).
    static let minimumEpisode: TimeInterval = 15 * 60 - 30
    /// Au-delà, deux mesures ne sont plus continues.
    static let maximumGap: TimeInterval = 15 * 60 + 30
    public static let tirDropLimit = 0.10
    static let baselineWeeks = 4
    static let minimumBaselineWeeks = 2
    /// Part minimale de la semaine couverte par des mesures (tranches de 5 min).
    static let minimumCoverage = 0.7
    /// Prudence : au septième jour, une baisse du temps dans la cible est traitée comme une hypoglycémie dès que la
    /// semaine compte un épisode sous 70 mg/dL (la valeur précédente ne revient pas si elle donne plus d'insuline).
    /// `false` : seuls les deux déclencheurs d'hypoglycémie interdisent de remonter l'insuline.
    static let lowDuringWeekCountsAsHypo = true

    public enum Trigger: Equatable, Sendable {
        case severeLow, repeatedLows, timeInRangeDrop

        public var reason: String {
            switch self {
            case .severeLow:
                return "La glycémie est restée sous 54 mg/dL pendant au moins 15 minutes depuis le changement."
            case .repeatedLows:
                return "La glycémie est passée trois fois sous 70 mg/dL en 7 jours depuis le changement."
            case .timeInRangeDrop:
                return "Au septième jour, le temps dans la cible a perdu plus de 10 points par rapport à la médiane des "
                    + "4 semaines précédentes."
            }
        }
    }

    public enum Verdict: Equatable, Sendable {
        case watching
        case rollback(Trigger)
        case kept
        /// Jour 7 passé sans hypo déclenchante, mais trop peu de mesures pour comparer le temps dans la cible.
        case notEvaluable
    }

    /// Débuts des épisodes d'au moins 15 minutes sous `threshold`. Un épisode finit après 15 minutes au-dessus
    /// ou après un trou de mesures.
    public static func episodes(below threshold: Double, in samples: [GlucosePoint]) -> [Date] {
        var result: [Date] = []
        var start: Date?, recovery: Date?, last: Date?
        var counted = false
        for s in samples.filter({ $0.mgdl.isFinite }).sorted(by: { $0.date < $1.date }) {
            if let last, s.date.timeIntervalSince(last) > maximumGap { start = nil; recovery = nil; counted = false }
            last = s.date
            if s.mgdl < threshold {
                recovery = nil
                let begun = start ?? s.date
                start = begun
                if !counted && s.date.timeIntervalSince(begun) >= minimumEpisode {
                    result.append(begun)
                    counted = true
                }
            } else if !counted {
                start = nil
            } else {
                let since = recovery ?? s.date
                recovery = since
                if s.date.timeIntervalSince(since) >= minimumEpisode { start = nil; recovery = nil; counted = false }
            }
        }
        return result
    }

    /// Temps dans la cible (70 à 180) d'une semaine qui commence à `start` ; nil : semaine trop peu couverte.
    static func weekTIR(samples: [GlucosePoint], from start: Date) -> Double? {
        let end = start.addingTimeInterval(observation)
        var buckets: [Int: (sum: Double, count: Int)] = [:]
        for s in samples where s.date >= start && s.date < end && s.mgdl.isFinite {
            let key = Int(s.date.timeIntervalSince(start) / 300)
            let old = buckets[key] ?? (0, 0)
            buckets[key] = (old.sum + s.mgdl, old.count + 1)
        }
        guard Double(buckets.count) >= minimumCoverage * observation / 300 else { return nil }
        let inRange = buckets.values.filter { v in
            let mean = v.sum / Double(v.count)
            return mean >= DailyDebrief.low && mean <= DailyDebrief.high
        }.count
        return Double(inRange) / Double(buckets.count)
    }

    /// Médiane du temps dans la cible des 4 semaines avant `date` (au moins 2 semaines assez couvertes).
    public static func baselineTIR(samples: [GlucosePoint], before date: Date) -> Double? {
        let weeks = (1...baselineWeeks).compactMap {
            weekTIR(samples: samples, from: date.addingTimeInterval(-Double($0) * observation))
        }.sorted()
        guard weeks.count >= minimumBaselineWeeks else { return nil }
        let middle = weeks.count / 2
        return weeks.count % 2 == 1 ? weeks[middle] : (weeks[middle - 1] + weeks[middle]) / 2
    }

    public static func evaluate(changeDate: Date, samples: [GlucosePoint], baselineTIR: Double?, now: Date) -> Verdict {
        let end = changeDate.addingTimeInterval(observation)
        let watched = samples.filter { $0.date >= changeDate && $0.date < end && $0.date <= now }
        if !episodes(below: severeLow, in: watched).isEmpty { return .rollback(.severeLow) }
        if episodes(below: low, in: watched).count >= lowEpisodesLimit { return .rollback(.repeatedLows) }
        guard now >= end else { return .watching }
        guard let baselineTIR, let observed = weekTIR(samples: watched, from: changeDate) else { return .notEvaluable }
        return observed < baselineTIR - tirDropLimit - 1e-9 ? .rollback(.timeInRangeDrop) : .kept
    }

    /// Vrai si ce retour arrière doit être traité comme déclenché par une hypoglycémie.
    public static func hypoRelated(_ trigger: Trigger, watched: [GlucosePoint]) -> Bool {
        trigger != .timeInRangeDrop || (lowDuringWeekCountsAsHypo && !episodes(below: low, in: watched).isEmpty)
    }

    /// Sens de l'effet quand la valeur monte : +1 donne plus d'insuline (ou plus tôt), -1 en donne moins (ou plus
    /// tard). Seuils de montée plus hauts : repas repéré plus tard. Heure habituelle plus tardive : envoi plus tard.
    public static func insulinDirection(_ parameter: String) -> Double {
        switch parameter {
        case "preBolusShare", "totalShare", "preBolusLead", "carbPercentile": return 1
        default: return -1
        }
    }

    /// Faux pour une heure habituelle : la déplacer fait entrer ou sortir une montée de la fenêtre du repas, où le
    /// seuil de pente est plus bas. Son effet sur l'insuline n'a donc pas de sens constant (relecture).
    public static func hasKnownDirection(_ parameter: String) -> Bool {
        !parameter.hasPrefix(AlgorithmSettings.offsetPrefix)
    }

    /// Valeur à rétablir. Après une hypo, jamais celle qui donne le plus d'insuline : la valeur en service est
    /// gardée quand la précédente en donnerait davantage, et aussi quand le sens du réglage n'est pas connu.
    public static func target(parameter: String, previous: Double, current: Double, afterHypo: Bool) -> Double {
        guard afterHypo else { return previous }
        guard hasKnownDirection(parameter) else { return current }
        return (previous - current) * insulinDirection(parameter) > 0 ? current : previous
    }
}
