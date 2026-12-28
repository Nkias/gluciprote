import Foundation

// Bolus duo et bolus carré faits de bolus normaux envoyés par l'app (décision de conception, L12 révisé).
// Logique pure : aucune dépendance pompe, `now` toujours en paramètre, aucune boucle sans borne.
// - Duo : dose / 2 en deux envois, intervalle 30 min par défaut (modifiable).
// - Carré : 1 à 2 h = un envoi toutes les 7 min, 2 à 3 h = toutes les 15 min (modifiables), dose divisée par le nombre d'envois.
// La basale continue pendant ces bolus. Un envoi reporté (prévision non fraîche, pompe injoignable, retard...) est RATTRAPÉ :
// ses unités s'ajoutent à l'envoi suivant possible (règle 2 retenue), sans jamais dépasser le total.

/// Règle du bolus carré : pour une durée comprise dans ]minMinutes ; maxMinutes], un envoi toutes les `intervalMinutes`.
public struct SquareRule: Codable, Equatable, Sendable {
    public var minMinutes: Int
    public var maxMinutes: Int
    public var intervalMinutes: Int
    public init(minMinutes: Int, maxMinutes: Int, intervalMinutes: Int) {
        self.minMinutes = minMinutes
        self.maxMinutes = maxMinutes
        self.intervalMinutes = intervalMinutes
    }
}

public struct SplitBolusSettings: Codable, Equatable, Sendable {
    public static let defaultDuoIntervalMinutes = 30
    public static let defaultSquareRules = [
        SquareRule(minMinutes: 60, maxMinutes: 120, intervalMinutes: 7),
        SquareRule(minMinutes: 120, maxMinutes: 180, intervalMinutes: 15)
    ]
    public static let duoDurationRange = 30...180   // minutes
    public static let squareDurationRange = 45...180   // minutes (45 : V104)
    public static let intervalRange = 1...180          // minutes

    public var duoIntervalMinutes: Int
    public var squareRules: [SquareRule]

    public init(duoIntervalMinutes: Int = SplitBolusSettings.defaultDuoIntervalMinutes,
                squareRules: [SquareRule] = SplitBolusSettings.defaultSquareRules) {
        self.duoIntervalMinutes = duoIntervalMinutes
        self.squareRules = squareRules
    }

    // Tolérant : toute clé absente reprend sa valeur par défaut.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        duoIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .duoIntervalMinutes)
            ?? SplitBolusSettings.defaultDuoIntervalMinutes
        squareRules = try c.decodeIfPresent([SquareRule].self, forKey: .squareRules)
            ?? SplitBolusSettings.defaultSquareRules
    }

    /// Intervalle du carré pour une durée (déjà bornée) : première règle dont la durée est <= maxMinutes
    /// (donc 120 min = 7 min). Aucune règle applicable : dernière règle, sinon 15 min.
    func squareInterval(forDuration minutes: Int) -> Int {
        let rule = squareRules.sorted { $0.maxMinutes < $1.maxMinutes }.first { minutes <= $0.maxMinutes }
            ?? squareRules.max { $0.maxMinutes < $1.maxMinutes }
        return Self.clampInterval(rule?.intervalMinutes ?? 15)
    }

    static func clampInterval(_ m: Int) -> Int { min(max(m, intervalRange.lowerBound), intervalRange.upperBound) }
}

public enum SplitBolusKind: String, Codable, Equatable, Sendable {
    case duo, square
    /// Nom employé dans les messages : « bolus duo » (en deux fois) ou « bolus carré » (sur une durée).
    public var label: String { self == .duo ? "bolus duo" : "bolus carré" }
    public var titleLabel: String { self == .duo ? "Bolus duo" : "Bolus carré" }
}

public enum SplitSendStatus: String, Codable, Equatable, Sendable {
    case pending, sent, skipped, cancelled
    /// Envoi reporté : ses unités ont été ajoutées à l'envoi suivant (ce créneau ne compte plus aucune unité).
    case deferred
}

public struct SplitSend: Codable, Equatable, Sendable {
    public let date: Date
    /// Unités de l'envoi : peuvent augmenter par rattrapage d'un envoi reporté ou diminuer par plafond du bolus maximal.
    public var units: Double
    public var status: SplitSendStatus
    public var sentAt: Date?
}

public enum SplitSendDecision: Equatable, Sendable {
    case send
    /// (V104) Tout permet l'envoi, sauf la prévision sous 70 : l'utilisateur doit la valider avec Face ID ou le code.
    case askValidation
    case skip(SkipReason)
    case cancelRest(CancelReason)

    public enum SkipReason: String, Equatable, Sendable { case pumpUnreachable, late, tooCloseToLastSend, notDue }
    public enum CancelReason: String, Equatable, Sendable { case forecastBelowFloor, glucoseUnknown, glucoseStale, manual, catchUpExpired }
}

public struct SplitBolusPlan: Codable, Equatable, Sendable {
    public static let pumpStepUnits = 0.05
    public static let minimumSendUnits = 0.05
    /// En dessous de cette prévision minimale, l'utilisateur valide ou le reste est annulé (V104).
    public static let forecastFloorMgdl = 70.0
    /// (V104) La validation d'une prévision basse vaut pour les envois suivants, jusqu'à 5 mg/dL plus bas. Au-delà : nouvelle demande.
    public static let acceptedForecastMargin = 5.0
    public static func forecastFloor(accepted: Double?) -> Double {
        guard let accepted, accepted.isFinite else { return forecastFloorMgdl }
        return min(forecastFloorMgdl, accepted - acceptedForecastMargin)
    }
    /// Une glycémie plus vieille que cela n'est plus « fraîche ».
    public static let freshGlucoseMinutes = 10.0
    /// Deux envois réels ne se rapprochent jamais de moins de la moitié de l'intervalle.
    public static let minSpacingFraction = 0.5
    /// Dernier envoi du plan reporté : il reste à rattraper jusqu'à cette durée après sa date, puis le reste est annulé (borne de sécurité).
    public static let catchUpWindowMinutes = 30

    public let kind: SplitBolusKind
    public let totalUnits: Double
    public let intervalMinutes: Int
    public var sends: [SplitSend]
    /// Date du dernier envoi du plan INITIAL (V103) : la borne de rattrapage de 30 min part de là et ne glisse jamais avec
    /// les envois ajoutés. nil : plan enregistré avant la V103.
    public let initialLastDate: Date?

    /// Dernier instant où un envoi du plan peut partir.
    public var catchUpDeadline: Date? {
        (initialLastDate ?? sends.map(\.date).max())?.addingTimeInterval(Double(Self.catchUpWindowMinutes) * 60)
    }

    /// Plan vide si la dose est inférieure au pas de la pompe. Envoi n°1 immédiat, les suivants à chaque intervalle.
    public init(kind: SplitBolusKind, totalUnits: Double, durationMinutes: Int? = nil,
                start: Date, settings: SplitBolusSettings = SplitBolusSettings()) {
        self.kind = kind
        let totalSteps = totalUnits.isFinite ? Int((totalUnits / Self.pumpStepUnits).rounded()) : 0
        self.totalUnits = Double(max(totalSteps, 0)) * Self.pumpStepUnits
        var interval: Int
        var wanted: Int
        switch kind {
        case .duo:
            interval = SplitBolusSettings.clampInterval(settings.duoIntervalMinutes)
            wanted = 2
        case .square:
            let r = SplitBolusSettings.squareDurationRange
            let d = min(max(durationMinutes ?? r.lowerBound, r.lowerBound), r.upperBound)
            interval = settings.squareInterval(forDuration: d)
            wanted = (d + interval - 1) / interval       // envois à 0, i, 2i... avant la fin de la durée
        }
        // Aucun envoi sous le minimum de la pompe : on réduit le nombre d'envois.
        let count = min(max(wanted, 1), max(totalSteps, 0))
        var list: [SplitSend] = []
        if count > 0 {
            let base = totalSteps / count
            let rest = totalSteps - base * count        // reste d'arrondi sur le dernier envoi
            for i in 0..<count {
                let steps = base + (i == count - 1 ? rest : 0)
                list.append(SplitSend(date: start.addingTimeInterval(Double(i * interval) * 60),
                                      units: Double(steps) * Self.pumpStepUnits, status: .pending, sentAt: nil))
            }
        }
        intervalMinutes = interval
        sends = list
        initialLastDate = list.last?.date
    }

    /// Part sûre maintenant, reste plus tard (`SafeMealPart`) : un bolus duo dont les deux parts sont inégales. nil : parts
    /// invalides ou intervalle hors de 20 à 30 min.
    public init?(firstUnits: Double, restUnits: Double, delayMinutes: Int, start: Date) {
        guard firstUnits.isFinite, restUnits.isFinite, (20...30).contains(delayMinutes) else { return nil }
        let first = Self.steps(firstUnits), rest = Self.steps(restUnits)
        guard first >= 1, rest >= 1 else { return nil }
        kind = .duo
        totalUnits = Double(first + rest) * Self.pumpStepUnits
        intervalMinutes = delayMinutes
        let second = start.addingTimeInterval(Double(delayMinutes) * 60)
        sends = [SplitSend(date: start, units: Double(first) * Self.pumpStepUnits, status: .pending, sentAt: nil),
                 SplitSend(date: second, units: Double(rest) * Self.pumpStepUnits, status: .pending, sentAt: nil)]
        initialLastDate = second
    }

    // MARK: Lecture (fonctions pures)

    /// Indice du prochain envoi dû : le premier envoi en attente dont la date est passée. Un seul à la fois.
    public func nextDueIndex(now: Date) -> Int? {
        guard let i = sends.firstIndex(where: { $0.status == .pending }), sends[i].date <= now else { return nil }
        return i
    }

    /// Insuline planifiée non envoyée (à compter dans l'insuline active).
    public var remainingPlannedUnits: Double {
        let steps = sends.filter { $0.status == .pending }.reduce(0) { $0 + Int(($1.units / Self.pumpStepUnits).rounded()) }
        return Double(steps) * Self.pumpStepUnits
    }

    public var isFinished: Bool { !sends.contains { $0.status == .pending } }

    /// Insuline des envois partis (livrés ou incertains), arrondie au pas de la pompe.
    public var sentUnits: Double {
        Double(sends.filter { $0.status == .sent }.reduce(0) { $0 + Self.steps($1.units) }) * Self.pumpStepUnits
    }

    static func steps(_ units: Double) -> Int { Int((units / pumpStepUnits).rounded()) }

    /// Indice du prochain envoi en attente après `index`.
    private func nextPendingIndex(after index: Int) -> Int? {
        sends.indices.first { $0 > index && sends[$0].status == .pending }
    }

    /// Décision juste avant l'envoi `index`. L'annulation passe avant le saut, le saut avant l'envoi.
    /// `asksValidation` (V104) : prévision sous le plancher, la question est posée au lieu d'annuler, et seulement si l'envoi
    /// pourrait partir tout de suite. `acceptedForecast` : prévision basse déjà validée.
    public func decision(index: Int, now: Date, pumpReachable: Bool, minForecastMgdl: Double?,
                         glucoseDate: Date?, asksValidation: Bool = false, acceptedForecast: Double? = nil) -> SplitSendDecision {
        guard sends.indices.contains(index), sends[index].status == .pending else { return .skip(.notDue) }
        guard let glucoseDate else { return .cancelRest(.glucoseUnknown) }
        guard now.timeIntervalSince(glucoseDate) <= Self.freshGlucoseMinutes * 60 else { return .cancelRest(.glucoseStale) }
        guard let f = minForecastMgdl, f.isFinite else { return .cancelRest(.glucoseUnknown) }
        let isLow = f < Self.forecastFloor(accepted: asksValidation ? acceptedForecast : nil)
        if isLow, !asksValidation { return .cancelRest(.forecastBelowFloor) }
        let scheduled = sends[index].date
        if scheduled > now { return .skip(.notDue) }
        // Dernier envoi en attente : il se rattrape jusqu'à 30 min exactement après sa date, quel que soit l'intervalle du plan
        // (décision de conception) ; les autres, un intervalle (reportés sur le suivant).
        if let deadline = catchUpDeadline, now > deadline { return .cancelRest(.catchUpExpired) }
        if nextPendingIndex(after: index) == nil {
            if now.timeIntervalSince(scheduled) > Double(Self.catchUpWindowMinutes) * 60 {
                return .cancelRest(.catchUpExpired)
            }
        } else if now.timeIntervalSince(scheduled) > Double(intervalMinutes) * 60 {
            return .skip(.late)
        }
        if let last = sends.compactMap(\.sentAt).max(),
           now.timeIntervalSince(last) < Double(intervalMinutes) * 60 * Self.minSpacingFraction {
            return .skip(.tooCloseToLastSend)
        }
        if !pumpReachable { return .skip(.pumpUnreachable) }
        return isLow ? .askValidation : .send
    }

    /// (V104) Unités qui partiraient maintenant : envoi dû et retards regroupés (rattrapage). Mêmes règles que l'envoi réel, sur une
    /// copie ; chaque tour reporte un envoi, la boucle est bornée. 0 : rien n'est dû.
    public func unitsDue(now: Date) -> Double {
        var copy = self
        while let i = copy.nextDueIndex(now: now) {
            switch copy.decision(index: i, now: now, pumpReachable: true, minForecastMgdl: Self.forecastFloorMgdl, glucoseDate: now) {
            case .send, .askValidation: return copy.sends[i].units
            case .skip: guard copy.postpone(index: i) else { return 0 }
            case .cancelRest: return 0
            }
        }
        return 0
    }

    /// « 1,35 U maintenant, 1,40 U à 15:02 » (duo) ; « 12 envois, un toutes les 7 min : 0,25 U maintenant, le dernier à 15:59 » (carré).
    public func summary(timeZone: TimeZone) -> String {
        guard let first = sends.first, let last = sends.last else { return "" }
        let now = "\(LoopActions.number(first.units)) U maintenant"
        if sends.count == 1 { return now + "." }
        if sends.count == 2 { return "\(now), \(LoopActions.number(last.units)) U à \(LoopActions.time(last.date, timeZone))." }
        return "\(sends.count) envois, un toutes les \(intervalMinutes) min : \(now), le dernier à \(LoopActions.time(last.date, timeZone))."
    }

    // MARK: Mise à jour

    public mutating func markSent(index: Int, at date: Date) {
        guard sends.indices.contains(index), sends[index].status == .pending else { return }
        sends[index].status = .sent
        sends[index].sentAt = date
    }

    /// Rattrapage : l'envoi `index` n'a pas pu partir mais rien n'est perdu. Ses unités s'ajoutent à l'envoi en attente suivant
    /// (qui reste UN seul envoi) et ce créneau passe à `.deferred`. Dernier envoi du plan : il reste en attente et repart au
    /// prochain passage valide (borne : `catchUpWindowMinutes`). Renvoie vrai si les unités ont été reportées sur un autre envoi.
    @discardableResult
    public mutating func postpone(index: Int) -> Bool {
        guard sends.indices.contains(index), sends[index].status == .pending,
              let next = nextPendingIndex(after: index) else { return false }
        sends[next].units = Double(Self.steps(sends[next].units) + Self.steps(sends[index].units)) * Self.pumpStepUnits
        sends[index].units = 0
        sends[index].status = .deferred
        return true
    }

    /// Plafond par envoi (bolus maximal de la pompe) : renvoie les unités qui peuvent partir ; le surplus est reporté sur
    /// l'envoi suivant, ou sur un nouvel envoi un intervalle plus tard si c'était le dernier et si ce créneau reste dans la borne de
    /// rattrapage (sinon le surplus n'est pas envoyé). Le total du plan n'est jamais dépassé.
    public mutating func capSend(index: Int, maxUnits: Double, now: Date) -> Double {
        guard sends.indices.contains(index), sends[index].status == .pending else { return 0 }
        let maxSteps = maxUnits.isFinite ? max(Int((maxUnits / Self.pumpStepUnits + 1e-9).rounded(.down)), 0) : 0
        let steps = Self.steps(sends[index].units)
        guard steps > maxSteps else { return sends[index].units }
        let surplus = steps - maxSteps
        sends[index].units = Double(maxSteps) * Self.pumpStepUnits
        if let next = nextPendingIndex(after: index) {
            sends[next].units = Double(Self.steps(sends[next].units) + surplus) * Self.pumpStepUnits
        } else {
            // Aucun créneau n'est créé au-delà de la borne de rattrapage (30 min après la date prévue du dernier envoi) :
            // le surplus n'est alors pas envoyé (moins d'insuline, jamais plus).
            let date = max(sends[index].date, now).addingTimeInterval(Double(intervalMinutes) * 60)
            if let deadline = catchUpDeadline, date <= deadline {
                sends.append(SplitSend(date: date, units: Double(surplus) * Self.pumpStepUnits, status: .pending, sentAt: nil))
            }
        }
        return sends[index].units
    }

    public mutating func markSkipped(index: Int) {
        guard sends.indices.contains(index), sends[index].status == .pending else { return }
        sends[index].status = .skipped
    }

    /// Annule tout le reste en attente (garde-fou ou décision de conception).
    public mutating func cancelRest() {
        for i in sends.indices where sends[i].status == .pending { sends[i].status = .cancelled }
    }

    /// Annulation manuelle : même effet, nommée pour la lisibilité des appelants.
    public mutating func cancelManually() { cancelRest() }
}
