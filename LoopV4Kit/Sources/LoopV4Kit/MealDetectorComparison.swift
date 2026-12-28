import Foundation

/// Comparaison mesurée par le banc d'essai (V106) : ce que retrouvent la détection actuelle et les détecteurs
/// proposés à l'écran sur les jours d'essai, jamais sur les jours qui ont servi au calibrage. Le banc la range dans
/// le fichier de réglages calibrés, pour que celui qui valide lise les chiffres sur l'iPhone avant de valider.
/// Comptes entiers seulement : aucun relevé, aucune heure de repas.
public struct MealDetectorComparison: Codable, Equatable, Sendable {
    public struct Figures: Codable, Equatable, Sendable {
        /// Repas saisis d'au moins 20 g retrouvés.
        public var mealsFound: Int
        /// Détections sans repas saisi à proximité, de jour comme de nuit.
        public var unmatched: Int
        /// Parmi elles, celles de la nuit (0 h – 6 h, la fenêtre du verrou de nuit).
        public var unmatchedAtNight: Int
        /// Parmi elles, celles que suit une montée d'au moins 40 mg/dL dans les 90 min : repas probablement non saisis.
        public var unmatchedWithRise: Int
        /// Délai médian entre le repas saisi et sa détection, en minutes ; nil si aucun repas n'est retrouvé.
        public var delayMinutes: Double?

        public init(mealsFound: Int, unmatched: Int, unmatchedAtNight: Int, unmatchedWithRise: Int,
                    delayMinutes: Double?) {
            self.mealsFound = mealsFound
            self.unmatched = unmatched
            self.unmatchedAtNight = unmatchedAtNight
            self.unmatchedWithRise = unmatchedWithRise
            self.delayMinutes = delayMinutes
        }

        init(_ metrics: BenchMetrics) {
            self.init(mealsFound: metrics.detected, unmatched: metrics.falseDay + metrics.falseNight,
                      unmatchedAtNight: metrics.falseNight, unmatchedWithRise: metrics.probableUnentered,
                      delayMinutes: metrics.delayMedian)
        }

        /// Détections sans repas saisi que ne suit aucune montée : celles qu'aucun repas n'explique.
        var withoutRise: Int { max(0, unmatched - unmatchedWithRise) }
    }

    public enum Verdict: Equatable, Sendable {
        case atLeastAsGood, notAsGood
    }

    public var testDays: Int
    /// Repas saisis d'au moins 20 g sur les jours d'essai.
    public var meals: Int
    public var reference: Figures
    /// Détecteurs proposés à l'écran ; clé : `MealDetectorChoice.rawValue`.
    public var candidates: [String: Figures]

    public init(testDays: Int, meals: Int, reference: Figures, candidates: [String: Figures]) {
        self.testDays = testDays
        self.meals = meals
        self.reference = reference
        self.candidates = candidates
    }

    /// Classement du banc → comparaison du fichier calibré. Sans la référence, il n'y a rien à comparer. Les
    /// variantes de l'étude que l'écran ne propose pas n'y entrent pas.
    public init?(ranking: [BenchMetrics]) {
        guard let reference = ranking.first(where: { $0.variant == MealDetectorChoice.reference.rawValue }) else {
            return nil
        }
        var candidates: [String: Figures] = [:]
        for choice in MealDetectorChoice.allCases where choice != .reference {
            if let metrics = ranking.first(where: { $0.variant == choice.rawValue }) {
                candidates[choice.rawValue] = Figures(metrics)
            }
        }
        self.init(testDays: reference.days, meals: reference.truthMeals, reference: Figures(reference),
                  candidates: candidates)
    }

    func figures(for choice: MealDetectorChoice) -> Figures? {
        choice == .reference ? nil : candidates[choice.rawValue]
    }

    /// Critère retenu avec l'utilisateur (Q1) : au moins autant de repas retrouvés ET pas plus de détections sans repas
    /// saisi que la détection actuelle. nil : aucun chiffre pour ce détecteur.
    public func verdict(for choice: MealDetectorChoice) -> Verdict? {
        guard let candidate = figures(for: choice) else { return nil }
        return candidate.mealsFound >= reference.mealsFound && candidate.unmatched <= reference.unmatched
            ? .atLeastAsGood : .notAsGood
    }

    /// Lignes de l'écran « Détection des repas » : les comptes des deux détecteurs, le verdict, puis chaque point
    /// moins bon que la détection actuelle, même quand le critère est rempli. Vide sans chiffre pour ce détecteur.
    public func lines(for choice: MealDetectorChoice) -> [String] {
        guard let candidate = figures(for: choice), let verdict = verdict(for: choice) else { return [] }
        var lines = [
            "Comparaison mesurée sur \(Self.count(testDays, "jour", "jours")) d’essai et "
                + "\(Self.count(meals, "repas saisi", "repas saisis")) d’au moins 20 g. Une détection est dite sans "
                + "montée quand la glycémie ne gagne pas au moins 40 mg/dL dans les 90 minutes qui suivent le début estimé.",
            Self.line(choice.label, candidate),
            Self.line("Détection actuelle", reference)
        ]
        switch verdict {
        case .atLeastAsGood:
            lines.append("Critère rempli : au moins autant de repas retrouvés et pas plus de détections sans repas "
                + "saisi que la détection actuelle.")
            if candidate.withoutRise > reference.withoutRise {
                lines.append("À savoir : davantage de détections sans montée "
                    + "(\(candidate.withoutRise) contre \(reference.withoutRise)).")
            }
            if candidate.unmatchedAtNight > reference.unmatchedAtNight {
                lines.append("À savoir : davantage de détections la nuit "
                    + "(\(candidate.unmatchedAtNight) contre \(reference.unmatchedAtNight)). Le verrou de nuit bloque "
                    + "toute dose de repas automatique entre 0 h et 6 h.")
            }
            if let later = Self.minutes(candidate.delayMinutes), let sooner = Self.minutes(reference.delayMinutes),
               later > sooner {
                lines.append("À savoir : confirmation plus tardive de \(later - sooner) min en médiane.")
            }
        case .notAsGood:
            var reasons: [String] = []
            if candidate.mealsFound < reference.mealsFound { reasons.append("moins de repas retrouvés") }
            if candidate.unmatched > reference.unmatched { reasons.append("plus de détections sans repas saisi") }
            lines.append("Critère non rempli : " + reasons.joined(separator: " et ")
                + " que la détection actuelle. La détection actuelle reste conseillée.")
        }
        return lines
    }

    private static func line(_ label: String, _ figures: Figures) -> String {
        var text = "\(label) : \(figures.mealsFound) repas \(figures.mealsFound > 1 ? "retrouvés" : "retrouvé"). "
            + "\(count(figures.unmatched, "détection", "détections")) sans repas saisi, dont "
            + "\(figures.withoutRise) sans montée et \(figures.unmatchedAtNight) la nuit."
        if let delay = minutes(figures.delayMinutes) { text += " Confirmation en \(delay) min (médiane)." }
        return text
    }

    /// Accord français : 0 et 1 au singulier.
    private static func count(_ value: Int, _ one: String, _ many: String) -> String {
        "\(value) \(value > 1 ? many : one)"
    }

    private static func minutes(_ value: Double?) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(value.rounded())
    }
}
