import Foundation

// Observation des repas repérés et non saisis (GP100-002, V103). Ce journal n'est lu par aucun calcul ni aucun envoi : il
// sert à juger plus tard, sur des cas réels, si un tel plan aurait été juste.

public enum DetectedMealPlanner {
    /// Un repas saisi dans l'heure qui précède ou suit le repérage : ce n'est plus un repas oublié.
    static let enteredMealWindow: TimeInterval = 3600

    /// nil : rien de repéré à cette boucle, repas déjà saisi, ou donnée inutilisable.
    public static func plan(for decision: GhostDecision, input: GhostInput, id: UUID = UUID()) -> DetectedMealPlan? {
        guard let meal = decision.detectedMeal, meal.estimatedCarbs.isFinite, meal.estimatedCarbs > 0,
              input.therapy.carbRatio.isFinite, input.therapy.carbRatio > 0,
              !input.meals.contains(where: { abs($0.date.timeIntervalSince(meal.start)) < enteredMealWindow }) else { return nil }
        let cap = min(BolusCeiling.limit, input.therapy.maxBolus.isFinite ? max(0, input.therapy.maxBolus) : 0)
        let target = min(cap, meal.estimatedCarbs / input.therapy.carbRatio)
        let next = decision.mealUnits.isFinite ? min(target, max(0, decision.mealUnits)) : 0
        return try? DetectedMealPlan(detectionID: id, origin: "ghost", plannedAt: decision.date, estimatedCarbs: meal.estimatedCarbs,
                                     targetUnits: target, nextPartUnits: next,
                                     historyEvidence: meal.insufficientHistory ? .insufficient : .sufficient)
    }
}

public final class DetectedMealPlanLog: @unchecked Sendable {
    public static let shared = DetectedMealPlanLog(directory: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("detected-meals", isDirectory: true))

    public struct Line: Codable, Equatable, Sendable {
        public var id: UUID
        public var date: Date
        public var carbs: Double
        public var targetUnits: Double
        public var nextPartUnits: Double
        public var history: String
        /// Toujours vrai : aucune dose n'est partie à cause de cette ligne.
        public var observationOnly: Bool
    }

    private let journal: DailyJournal<Line>

    public init(directory: URL, writer: JournalWriter = .shared) {
        journal = DailyJournal<Line>(directory: directory, prefix: "detected-meals", retentionDays: 365, dateOf: { $0.date },
                                     writer: writer)
    }

    public func observe(_ decision: GhostDecision, input: GhostInput) {
        guard let plan = DetectedMealPlanner.plan(for: decision, input: input) else { return }
        journal.append(Line(id: plan.detectionID, date: plan.plannedAt, carbs: plan.estimatedCarbs, targetUnits: plan.targetUnits,
                            nextPartUnits: plan.nextPartUnits, history: plan.historyEvidence.rawValue, observationOnly: true),
                       now: plan.plannedAt)
    }

    public func lines(from: Date, to: Date) -> [Line] { journal.lines(from: from, to: to) }
}
