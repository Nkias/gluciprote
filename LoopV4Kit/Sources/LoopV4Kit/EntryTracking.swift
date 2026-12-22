import Foundation

/// Ce que la carte affiche d'un repas saisi dans l'épisode : première part, reste prévu, résultat du dernier reste.
public struct EntryTracking: Codable, Equatable, Sendable {
    public var episodeID: UUID
    public var firstPartUnits: Double
    public var plannedRemainder: Double?
    /// Fin du délai annulable de 12 s ; nil : plus d'attente.
    public var waitingUntil: Date?
    /// « sent », « uncertain » ou « refused » ; nil : aucun résultat.
    public var resultKind: String?
    public var resultUnits: Double?
    public var resultReason: String?

    public init(episodeID: UUID, firstPartUnits: Double, plannedRemainder: Double? = nil, waitingUntil: Date? = nil, resultKind: String? = nil, resultUnits: Double? = nil, resultReason: String? = nil) {
        self.episodeID = episodeID
        self.firstPartUnits = firstPartUnits
        self.plannedRemainder = plannedRemainder
        self.waitingUntil = waitingUntil
        self.resultKind = resultKind
        self.resultUnits = resultUnits
        self.resultReason = resultReason
    }
}
