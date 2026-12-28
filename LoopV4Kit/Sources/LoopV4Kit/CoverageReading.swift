import Foundation

// V106 lot D (décision de conception) : ligne du tableau de bord « glucides couverts, glucides actifs, écart », prévision
// à 1 h, 2 h et 4 h avec sa marge, et mention « réajustement manuel nécessaire ou non ». Aide à la lecture seulement :
// rien ici ne calcule ni n'envoie une dose. Loop calcule la dose au moment du bolus, sur son écran Bolus.
// Fonctions pures : l'instant et toutes les mesures sont passés en paramètres.

public struct CoverageInput: Sendable {
    public struct Point: Sendable {
        public var date: Date
        public var mgdl: Double
        public init(date: Date, mgdl: Double) { self.date = date; self.mgdl = mgdl }
    }

    public var now: Date
    public var timeZone: TimeZone
    /// Dernière mesure du capteur (mg/dL) et son heure.
    public var glucose: Double?
    public var glucoseDate: Date?
    /// Insuline active de Loop, en U.
    public var insulinOnBoard: Double?
    /// Glucides actifs de Loop, en g.
    public var carbsOnBoard: Double?
    /// Rapport glucides de cette heure : grammes couverts par 1 U.
    public var carbRatio: Double?
    /// Fin de la dernière boucle de Loop.
    public var lastLoop: Date?
    /// Prévision de l'algorithme qui pilote, en mg/dL.
    public var forecast: [Point]
    /// Écart moyen mesuré entre les prévisions passées et le capteur (mg/dL), par horizon en minutes.
    public var measuredErrors: [Int: Double]
    /// Plage cible, en mg/dL.
    public var rangeLow: Double
    public var rangeHigh: Double
    /// Une dose est en cours ou programmée (repas automatique, bolus duo ou carré).
    public var insulinPlanned: Bool
    /// Bolus que Loop recommande à cet instant, en U ; nil : inconnu (calcul impossible, bolus en cours).
    public var loopRecommendation: Double?

    public init(now: Date, timeZone: TimeZone, glucose: Double?, glucoseDate: Date?, insulinOnBoard: Double?,
                carbsOnBoard: Double?, carbRatio: Double?, lastLoop: Date?, forecast: [Point],
                measuredErrors: [Int: Double], rangeLow: Double, rangeHigh: Double, insulinPlanned: Bool,
                loopRecommendation: Double?) {
        self.now = now
        self.timeZone = timeZone
        self.glucose = glucose
        self.glucoseDate = glucoseDate
        self.insulinOnBoard = insulinOnBoard
        self.carbsOnBoard = carbsOnBoard
        self.carbRatio = carbRatio
        self.lastLoop = lastLoop
        self.forecast = forecast
        self.measuredErrors = measuredErrors
        self.rangeLow = rangeLow
        self.rangeHigh = rangeHigh
        self.insulinPlanned = insulinPlanned
        self.loopRecommendation = loopRecommendation
    }
}

public struct CoverageReading: Equatable, Sendable {
    /// Prévision à une échéance. `mgdl` nil : aucune valeur à cette échéance (jamais extrapolée).
    public struct Horizon: Equatable, Sendable {
        public var minutes: Int
        public var mgdl: Double?
        /// Marge d'erreur, en mg/dL.
        public var margin: Double
        /// Faux : marge prise dans la table par défaut.
        public var measured: Bool
    }

    public enum Verdict: Equatable, Sendable {
        /// Réajustement : il manque de l'insuline, une quantité indicative est donnée.
        case moreInsulin
        /// Il manquerait de l'insuline, mais Loop ne recommande pas de bolus ou sa recommandation est inconnue.
        case unconfirmed
        /// Il manquerait de l'insuline, mais une dose est déjà en cours ou programmée.
        case planned
        /// Réajustement : plus d'insuline active que de glucides, prévision sous la cible.
        case excessInsulin
        case none
        /// L'écart et la prévision ne vont pas dans le même sens.
        case contradictory
        /// Glycémie basse, ou prévue basse dans les 4 h.
        case low
        case noForecast
    }

    /// Ce qui borne la quantité indicative.
    public enum Limit: Equatable, Sendable { case loop, ceiling }

    /// Insuline active multipliée par le rapport glucides, en g.
    public var coveredGrams: Double
    public var activeGrams: Double
    /// Actifs moins couverts.
    public var gapGrams: Double
    public var gapUnits: Double
    /// Toujours les trois échéances : 1 h, 2 h et 4 h.
    public var horizons: [Horizon]
    public var verdict: Verdict
    /// Quantité indicative, en U : seulement avec le verdict `moreInsulin`.
    public var suggestedUnits: Double?
    public var limit: Limit?
    /// Recommandation de Loop lisible (verdict `unconfirmed` : faux, elle est inconnue ; vrai, elle est nulle).
    public var loopRecommendationKnown: Bool
    /// Entre 0 h et 6 h : aucune dose automatique ne part.
    public var night: Bool

    public enum Missing: Equatable, Sendable { case glucose, loop, insulin, carbs, ratio, range }
    public enum Outcome: Equatable, Sendable {
        case unavailable(Missing)
        case reading(CoverageReading)
    }

    public static let horizonMinutes = [60, 120, 240]
    /// Marges par défaut (mg/dL), sans écart mesuré à cet horizon. Valeurs de conception, non mesurées.
    static let defaultMargins: [Int: Double] = [60: 30, 120: 45, 240: 60]
    /// Écart au-delà duquel un réajustement peut être nécessaire, en g.
    static let gapThresholdGrams = 10.0
    static let lowGlucose = 70.0
    /// Une mesure ou une boucle plus vieille que 15 min ne permet aucune lecture.
    static let glucoseFreshness: TimeInterval = 15 * 60
    static let loopFreshness: TimeInterval = 15 * 60
    /// Une prévision dont le premier point a plus de 30 min n'est pas lue.
    static let forecastFreshness: TimeInterval = 30 * 60
    /// Écart maximal entre une échéance et le point de prévision retenu.
    static let pointTolerance: TimeInterval = 15 * 60

    /// Une donnée absente ou ancienne rend l'ensemble indisponible : jamais de valeur estimée à la place.
    public static func make(_ input: CoverageInput) -> Outcome {
        func fresh(_ date: Date?, _ limit: TimeInterval) -> Bool {
            guard let date else { return false }
            let age = input.now.timeIntervalSince(date)
            return age >= -60 && age <= limit
        }
        guard let glucose = input.glucose, glucose.isFinite, glucose > 0,
              fresh(input.glucoseDate, glucoseFreshness) else { return .unavailable(.glucose) }
        guard fresh(input.lastLoop, loopFreshness) else { return .unavailable(.loop) }
        guard let iob = input.insulinOnBoard, iob.isFinite else { return .unavailable(.insulin) }
        guard let cob = input.carbsOnBoard, cob.isFinite, cob >= 0 else { return .unavailable(.carbs) }
        guard let ratio = input.carbRatio, ratio.isFinite, ratio > 0 else { return .unavailable(.ratio) }
        guard input.rangeLow.isFinite, input.rangeHigh.isFinite, input.rangeLow > 0,
              input.rangeLow < input.rangeHigh else { return .unavailable(.range) }

        // Insuline active négative (basale coupée) : comptée 0, pour ne jamais gonfler l'écart.
        let covered = max(0, iob) * ratio
        let gap = cob - covered

        // Prévision : points lisibles d'une courbe récente, jusqu'à 4 h.
        let valid = input.forecast.filter { $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        let recent = valid.first.map { input.now.timeIntervalSince($0.date) <= forecastFreshness } ?? false
        let end = input.now.addingTimeInterval(Double(horizonMinutes.max() ?? 240) * 60 + pointTolerance)
        let points = recent ? valid.filter { $0.date <= end } : []

        func measured(_ minutes: Int) -> Double? {
            input.measuredErrors[minutes].flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
        let horizons = horizonMinutes.map { minutes -> Horizon in
            let target = input.now.addingTimeInterval(Double(minutes) * 60)
            let nearest = points.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
            let value = nearest.flatMap { abs($0.date.timeIntervalSince(target)) <= pointTolerance ? $0.mgdl : nil }
            if let error = measured(minutes) {
                return Horizon(minutes: minutes, mgdl: value, margin: error, measured: true)
            }
            // À 4 h, rien n'est mesuré aujourd'hui : la marge par défaut, jamais sous l'écart mesuré à 3 h.
            let fallback = defaultMargins[minutes] ?? 60
            let margin = minutes == 240 ? max(fallback, measured(180) ?? 0) : fallback
            return Horizon(minutes: minutes, mgdl: value, margin: margin, measured: false)
        }

        var verdict: Verdict
        var units: Double?
        var limit: Limit?
        var recommendationKnown = false
        if glucose < lowGlucose || points.contains(where: { $0.mgdl < lowGlucose }) {
            verdict = .low
        } else if let two = horizons.first(where: { $0.minutes == 120 })?.mgdl {
            let above = two > input.rangeHigh, below = two < input.rangeLow
            if abs(gap) <= gapThresholdGrams || (!above && !below) {
                verdict = .none
            } else if above && gap > 0 {
                if input.insulinPlanned {
                    // Dans le doute, la même insuline n'est jamais comptée deux fois.
                    verdict = .planned
                } else if let recommended = input.loopRecommendation, recommended.isFinite, recommended >= 0 {
                    recommendationKnown = true
                    let wanted = min(gap / ratio, recommended)
                    let rounded = CorrectionPolicy.roundDown(min(wanted, BolusCeiling.limit))
                    if rounded > 0 {
                        verdict = .moreInsulin
                        units = rounded
                        limit = wanted > BolusCeiling.limit ? .ceiling : recommended < gap / ratio ? .loop : nil
                    } else {
                        verdict = .unconfirmed
                    }
                } else {
                    verdict = .unconfirmed
                }
            } else if below && gap < 0 {
                verdict = .excessInsulin
            } else {
                verdict = .contradictory
            }
        } else {
            verdict = .noForecast
        }

        return .reading(CoverageReading(
            coveredGrams: covered, activeGrams: cob, gapGrams: gap, gapUnits: gap / ratio, horizons: horizons,
            verdict: verdict, suggestedUnits: units, limit: limit, loopRecommendationKnown: recommendationKnown,
            night: NightWindow.contains(input.now, timeZone: input.timeZone)))
    }
}

/// Textes de la carte. `factor` et `unit` : unité de glycémie affichée (1 et « mg/dL » par défaut).
public struct CoverageTexts: Equatable, Sendable {
    /// Ligne « couverts, actifs, écart » ; nil : indisponible.
    public var line: String?
    public var horizons: [String]
    public var verdict: String
    /// Quantité indicative ; nil : aucune.
    public var suggestion: String?
    public var notes: [String]
    /// Vrai : proposer le bouton qui ouvre l'écran Bolus de Loop. Le tableau de bord n'envoie jamais de dose.
    public var offersBolusScreen: Bool

    public static let indicative = "Indicatif : Loop calcule la dose au moment du bolus."

    public static func make(_ outcome: CoverageReading.Outcome, factor: Double = 1, unit: String = "mg/dL",
                            digits: Int = 0) -> CoverageTexts {
        switch outcome {
        case .unavailable(let missing):
            let why: String
            switch missing {
            case .glucose: why = "pas de mesure du capteur de moins de 15 min"
            case .loop: why = "Loop n'a pas terminé de boucle depuis 15 min"
            case .insulin: why = "l'insuline active est inconnue"
            case .carbs: why = "les glucides actifs sont inconnus"
            case .ratio: why = "le rapport glucides est absent"
            case .range: why = "la plage cible est illisible"
            }
            return CoverageTexts(line: nil, horizons: [], verdict: "Indisponible : \(why).", suggestion: nil, notes: [],
                                 offersBolusScreen: false)
        case .reading(let r):
            func number(_ value: Double) -> String { LoopActionsText.number(value) }
            /// « +30 », « −12 » (signe moins typographique) ou « 0 ».
            func signed(_ value: Double) -> String {
                value > 0 ? "+\(number(value))" : value < 0 ? "−\(number(-value))" : "0"
            }
            func glucose(_ mgdl: Double) -> String {
                String(format: "%.\(max(0, digits))f", mgdl * factor).replacingOccurrences(of: ".", with: ",")
            }
            let gapUnits = (r.gapUnits * 100).rounded() / 100
            let line = "Glucides couverts par l'insuline active : \(number(r.coveredGrams.rounded())) g. "
                + "Glucides encore actifs : \(number(r.activeGrams.rounded())) g. "
                + "Écart : \(signed(r.gapGrams.rounded())) g, soit \(signed(gapUnits)) U."
            let horizons = r.horizons.map { horizon -> String in
                let label = "Dans \(horizon.minutes / 60) h"
                guard let value = horizon.mgdl else { return "\(label) : indisponible." }
                return "\(label) : \(glucose(value)) \(unit), marge \(horizon.measured ? "" : "par défaut ")± \(glucose(horizon.margin))."
            }
            let verdict: String
            switch r.verdict {
            case .moreInsulin:
                verdict = "Réajustement manuel nécessaire : il manque de l'insuline pour les glucides actifs."
            case .unconfirmed:
                verdict = "Réajustement manuel à vérifier : il manque de l'insuline d'après les glucides actifs, mais "
                    + (r.loopRecommendationKnown ? "Loop ne recommande pas de bolus à cet instant."
                                                 : "la recommandation de Loop est indisponible.")
            case .planned:
                verdict = "Pas de réajustement pour l'instant : une dose est déjà en cours ou programmée."
            case .excessInsulin:
                verdict = "Réajustement manuel nécessaire : il y a plus d'insuline active que de glucides à absorber. "
                    + "Surveille ta glycémie et prends des glucides si besoin."
            case .none:
                verdict = "Pas de réajustement manuel nécessaire."
            case .contradictory:
                verdict = "Signaux contradictoires : l'écart et la prévision à 2 h ne vont pas dans le même sens. "
                    + "Aucune quantité n'est indiquée."
            case .low:
                verdict = "Glycémie basse ou prévue basse dans les 4 h : aucune quantité d'insuline n'est indiquée. "
                    + "Resucre-toi si besoin."
            case .noForecast:
                verdict = "Prévision à 2 h indisponible : impossible de dire s'il faut réajuster."
            }
            var suggestion: String?
            if r.verdict == .moreInsulin, let units = r.suggestedUnits {
                let bound: String
                switch r.limit {
                case .loop: bound = ", limitée par la recommandation actuelle de Loop"
                case .ceiling: bound = ", limitée au plafond de \(number(BolusCeiling.limit)) U"
                case nil: bound = ""
                }
                suggestion = "Quantité indicative : environ \(number(units)) U\(bound). \(indicative)"
            }
            let offers = r.verdict == .moreInsulin || r.verdict == .unconfirmed
            var notes: [String] = []
            if r.night, offers {
                notes.append("Entre 0 h et 6 h, aucune dose automatique ne part. Un bolus que tu décides part comme le jour.")
            }
            return CoverageTexts(line: line, horizons: horizons, verdict: verdict, suggestion: suggestion, notes: notes,
                                 offersBolusScreen: offers)
        }
    }
}
