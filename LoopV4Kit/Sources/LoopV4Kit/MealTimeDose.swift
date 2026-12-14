import Foundation

/// Dose de l'heure du repas d'après les habitudes, avec « Plus » et « Moins » (v98, partie 6, 06/12/2026).
/// Logique pure : la dose recalculée suit ensuite exactement le même chemin et les mêmes verrous que « Valider »
/// (ou que l'épisode du repas automatique) ; rien ici n'envoie d'insuline ni n'assouplit un verrou.
public enum MealTimeDose {
    /// « Moins » (× 0,7) ou « Plus » (× 1,3), les facteurs de `AutoMealSize`.
    public enum Choice: String, Codable, Equatable, Sendable {
        case less, more

        public var factor: Double { self == .more ? AutoMealSize.larger.factor : AutoMealSize.smaller.factor }
        public var label: String { self == .more ? "Plus" : "Moins" }
        /// Texte des boutons de notification : « Plus (×1,3) ».
        public var actionTitle: String { self == .more ? "Plus (×1,3)" : "Moins (×0,7)" }
    }

    /// Dose habituelle d'une proposition de repas à l'heure habituelle, et le choix déjà fait.
    public struct Habitual: Codable, Equatable, Sendable {
        public var baseUnits: Double
        public var moment: MealMoment
        public var choice: Choice?
        public init(baseUnits: Double, moment: MealMoment, choice: Choice? = nil) {
            self.baseUnits = baseUnits
            self.moment = moment
            self.choice = choice
        }
    }

    /// Plus petit pas de la pompe : en dessous, rien à proposer.
    public static let minimumUnits = CorrectionPolicy.pumpStep

    public struct Scaled: Equatable, Sendable {
        /// Dose retenue, arrondie vers le bas au pas de la pompe, bornée par le bolus maximum et 25 U.
        public var units: Double
        /// Ce qui dépasse le plafond : affiché, jamais envoyé seul.
        public var surplus: Double
    }

    /// nil : boucle ouverte, dose ou plafond illisible. « Moins » ne descend jamais sous 0 ; « Plus » est borné par
    /// `AutoMealCeiling` (le surplus est rendu à part).
    public static func scaled(base: Double, choice: Choice, maxBolus: Double?, mode: LoopMode) -> Scaled? {
        guard mode != .open, base.isFinite, base > 0 else { return nil }
        guard let split = AutoMealCeiling.split(total: max(0, base * choice.factor), maxBolus: maxBolus) else { return nil }
        return Scaled(units: max(0, split.capped), surplus: split.surplus)
    }

    /// « Déjeuner habituel : 4,5 U proposées d'après tes habitudes ».
    public static func sourceText(moment: MealMoment, units: Double) -> String {
        "\(moment.frenchLabel) habituel : \(LoopActions.number(units)) U proposées d'après tes habitudes"
    }

    /// Texte de la carte : « Déjeuner : 4,5 U d'après tes habitudes ».
    public static func cardText(moment: MealMoment, units: Double) -> String {
        "\(moment.frenchLabel) : \(LoopActions.number(units)) U d'après tes habitudes"
    }
}
