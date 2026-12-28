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

    /// (V104) Calcul de la dose habituelle tel que Gluciprote l'a fait à l'alerte : « Plus » et « Moins » multiplient les
    /// glucides puis refont ce calcul. Jamais réécrit : les appuis ne se cumulent pas.
    public struct Basis: Codable, Equatable, Sendable {
        public var carbs: Double
        public var carbRatio: Double
        public var correctionUnits: Double
        public var deductedInsulin: Double
        /// Pas de bolus réglé dans Gluciprote (arrondi vers le bas, comme à l'alerte).
        public var step: Double
        /// Bolus maximum connu de Gluciprote à l'alerte ; nil : aucun.
        public var maxBolus: Double?

        /// nil : valeur illisible (elle ferait aussi échouer l'écriture de tout l'état).
        public init?(carbs: Double, carbRatio: Double, correctionUnits: Double, deductedInsulin: Double,
                     step: Double = 0.05, maxBolus: Double? = nil) {
            guard carbs.isFinite, carbs > 0, carbRatio.isFinite, carbRatio > 0, correctionUnits.isFinite,
                  deductedInsulin.isFinite, deductedInsulin >= 0, step.isFinite, step > 0,
                  maxBolus.map({ $0.isFinite && $0 > 0 }) ?? true else { return nil }
            self.carbs = carbs
            self.carbRatio = carbRatio
            self.correctionUnits = correctionUnits
            self.deductedInsulin = deductedInsulin
            self.step = step
            self.maxBolus = maxBolus
        }

        public func carbs(for choice: Choice?) -> Double { carbs * (choice?.factor ?? 1) }

        /// Avant plafonds. `choice` nil : la dose de l'alerte.
        public func units(for choice: Choice?) -> Double {
            let raw = max(0, carbs(for: choice) / carbRatio + correctionUnits - deductedInsulin)
            return (raw / step + 1e-9).rounded(.down) * step
        }
    }

    /// Dose habituelle d'une proposition de repas à l'heure habituelle, et le choix déjà fait.
    public struct Habitual: Codable, Equatable, Sendable {
        public var baseUnits: Double
        public var moment: MealMoment
        public var choice: Choice?
        /// (V104) nil : glucides habituels inconnus (proposition enregistrée par la V103).
        public var basis: Basis?
        public init(baseUnits: Double, moment: MealMoment, choice: Choice? = nil, basis: Basis? = nil) {
            self.baseUnits = baseUnits
            self.moment = moment
            self.choice = choice
            self.basis = basis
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

    /// (V104) Glucides multipliés, puis même calcul. nil : boucle ouverte ou plafond illisible. 0 U est un résultat valide.
    public static func scaled(basis: Basis, choice: Choice, maxBolus: Double?, mode: LoopMode) -> Scaled? {
        guard mode != .open, let maxBolus,
              let split = AutoMealCeiling.split(total: basis.units(for: choice),
                                                maxBolus: min(maxBolus, basis.maxBolus ?? maxBolus)) else { return nil }
        return Scaled(units: split.capped, surplus: split.surplus)
    }

    /// Calcul de la V103, gardé (V104) quand les glucides habituels sont inconnus (montée hors repas, repas détecté,
    /// fichier écrit par la V103, « Je mange » plafonné par Loop) : c'est alors la DOSE qui est multipliée, et le texte le dit.
    /// nil : boucle ouverte, dose ou plafond illisible. « Moins » ne descend jamais sous 0 ; « Plus » est borné par
    /// `AutoMealCeiling` (le surplus est rendu à part).
    public static func scaled(base: Double, choice: Choice, maxBolus: Double?, mode: LoopMode) -> Scaled? {
        guard mode != .open, base.isFinite, base > 0 else { return nil }
        guard let split = AutoMealCeiling.split(total: max(0, base * choice.factor), maxBolus: maxBolus) else { return nil }
        return Scaled(units: max(0, split.capped), surplus: split.surplus)
    }

    /// (V104) « 65 g au lieu de 50 g », ou ce qui est multiplié quand le calcul sur les glucides est impossible.
    public static func changeText(choice: Choice, usualCarbs: Double?) -> String {
        guard let usualCarbs else {
            return "dose \(choice == .more ? "×1,3" : "×0,7") (pas les glucides)"
        }
        return "\(LoopActions.number((usualCarbs * choice.factor).rounded())) g au lieu de \(LoopActions.number(usualCarbs.rounded())) g"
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
