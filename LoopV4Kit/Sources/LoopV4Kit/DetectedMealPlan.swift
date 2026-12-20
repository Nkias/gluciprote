import Foundation

/// Contrat de données pour un repas détecté et non saisi.
/// Ne prescrit ni calcul, ni envoi, ni autorisation de dose.
public struct DetectedMealPlan: Equatable, Sendable {
    public enum HistoryEvidence: String, Encodable, Sendable {
        case sufficient, insufficient, unknown
    }

    public enum ValidationError: Error, Equatable, Sendable {
        case missingOrigin, invalidTimestamp, invalidCarbs, invalidTarget, invalidNextPart
    }

    public let detectionID: UUID
    public let origin: String
    public let plannedAt: Date
    public let estimatedCarbs: Double
    public let targetUnits: Double
    public let nextPartUnits: Double
    public let historyEvidence: HistoryEvidence

    public init(detectionID: UUID, origin: String, plannedAt: Date, estimatedCarbs: Double,
                targetUnits: Double, nextPartUnits: Double, historyEvidence: HistoryEvidence) throws {
        guard !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.missingOrigin
        }
        guard plannedAt.timeIntervalSinceReferenceDate.isFinite else { throw ValidationError.invalidTimestamp }
        guard estimatedCarbs.isFinite, estimatedCarbs > 0 else { throw ValidationError.invalidCarbs }
        guard targetUnits.isFinite, targetUnits >= 0 else { throw ValidationError.invalidTarget }
        guard nextPartUnits.isFinite, nextPartUnits >= 0, nextPartUnits <= targetUnits else {
            throw ValidationError.invalidNextPart
        }
        self.detectionID = detectionID
        self.origin = origin
        self.plannedAt = plannedAt
        self.estimatedCarbs = estimatedCarbs
        self.targetUnits = targetUnits
        self.nextPartUnits = nextPartUnits
        self.historyEvidence = historyEvidence
    }
}
