import Foundation

/// Politique pure d'un repas ajouté après coup (repas oublié, v99 points 10 et 11) : remplacer, ajouter ou garder sans dose.
/// Aucune insuline n'est jamais ajoutée ici : seul un geste explicite sur l'écran Repas envoie une dose (ambiguïté 6).

/// Repas déjà connu de Loop (« Je mange » ou repas automatique) dont les glucides sont estimés.
/// Origine des glucides déjà présents. Aucune provenance n'est stockée à ce jour dans les entrées de Loop :
/// l'appelant la renseigne, et l'inconnu est traité comme une saisie de l'utilisateur (addition, jamais d'effacement).
enum LateMealCarbSource: Equatable {
    case estimatedByApp
    case enteredByUser
    case unknown
}

struct LateMealReference: Equatable {
    var date: Date
    /// Glucides déjà présents pour ce moment (estimés ou saisis selon `source`).
    var estimatedCarbs: Double
    var source: LateMealCarbSource = .unknown
}

/// Ce que l'utilisateur a demandé explicitement à l'enregistrement.
enum LateMealRequest: Equatable {
    /// Aucun choix particulier : la politique décide (remplacement ou ajout).
    case standard
    /// « Ajouter sans dose » : jamais présélectionné, toujours un geste.
    case withoutDose
}

enum LateMealAction: Equatable {
    /// Les glucides estimés dans Loop sont remplacés par ceux saisis, jamais additionnés.
    case replaceEstimatedCarbs
    /// Repas d'un autre moment : ajouté comme un repas normal.
    case add
    /// Repas gardé (historique, analyses, Santé, photo) mais rien n'est envoyé à Loop.
    case addWithoutDose
    /// Glucides négatifs, nuls ou non finis : refus explicite, aucun calcul, rien n'est envoyé.
    case rejected
}

struct LateMealDecision: Equatable {
    var action: LateMealAction
    /// Glucides à transmettre à Loop pour ce repas ; nil quand rien ne part.
    var carbsToSend: Double?
    /// Total que Loop doit contenir pour ce moment : jamais la somme du repas estimé et du repas saisi en cas de remplacement.
    var carbsInLoop: Double?
    /// Insuline ajoutée par cette décision : toujours 0 (la dose ne part que par la saisie normale).
    let insulinUnitsAdded: Double = 0
    var message: String
}

enum LateMealPolicy {
    /// Fenêtre autour d'un « Je mange » ou d'un repas automatique : au plus 3 h (3 h pile incluse, option la plus prudente).
    static let sameMealWindow: TimeInterval = 3 * 3600

    /// Repas de référence du même moment : le plus proche dans la fenêtre.
    static func sameMomentReference(for mealDate: Date, among references: [LateMealReference]) -> LateMealReference? {
        references
            .filter { abs($0.date.timeIntervalSince(mealDate)) <= sameMealWindow }
            .min { abs($0.date.timeIntervalSince(mealDate)) < abs($1.date.timeIntervalSince(mealDate)) }
    }

    /// Toutes les références de la fenêtre (3 h pile incluse).
    static func referencesInWindow(for mealDate: Date, among references: [LateMealReference]) -> [LateMealReference] {
        references.filter { abs($0.date.timeIntervalSince(mealDate)) <= sameMealWindow }
    }

    static func decide(mealDate: Date, carbs: Double, request: LateMealRequest = .standard, references: [LateMealReference]) -> LateMealDecision {
        guard carbs.isFinite, carbs > 0 else {
            return LateMealDecision(action: .rejected, carbsToSend: nil, carbsInLoop: nil,
                                    message: "Glucides refusés : la valeur doit être un nombre strictement positif. Rien n'est envoyé à Loop.")
        }
        if request == .withoutDose {
            return LateMealDecision(action: .addWithoutDose, carbsToSend: nil, carbsInLoop: nil,
                                    message: "Repas gardé dans l'historique, sans dose : aucun glucide n'est envoyé à Loop.")
        }
        let inWindow = referencesInWindow(for: mealDate, among: references)
        guard !inWindow.isEmpty else {
            return LateMealDecision(action: .add, carbsToSend: carbs, carbsInLoop: nil,
                                    message: "Repas ajouté à Loop avec ses glucides.")
        }
        func fmt(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1))) }
        // Saisies de l'utilisateur et provenances inconnues : conservées et additionnées. Toute estimation de l'app : remplacée.
        let kept = inWindow.filter { $0.source != .estimatedByApp }.reduce(0) { $0 + $1.estimatedCarbs }
        let estimated = inWindow.filter { $0.source == .estimatedByApp }.reduce(0) { $0 + $1.estimatedCarbs }
        let total = kept + carbs
        if inWindow.contains(where: { $0.source == .estimatedByApp }) {
            let keptNote = kept > 0 ? " et s'ajoutent aux \(fmt(kept)) g saisis" : ""
            return LateMealDecision(action: .replaceEstimatedCarbs, carbsToSend: carbs, carbsInLoop: total,
                                    message: "Ces glucides remplacent les \(fmt(estimated)) g estimés (« Je mange » ou repas automatique)\(keptNote) : Loop compte \(fmt(total)) g. Aucune insuline n'est envoyée ici.")
        }
        return LateMealDecision(action: .add, carbsToSend: carbs, carbsInLoop: total,
                                message: "Ces glucides s'ajoutent à ceux déjà saisis : Loop compte \(fmt(total)) g. Aucune insuline n'est envoyée ici.")
    }
}
