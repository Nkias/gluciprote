import Foundation

// Historique de la pompe tel que le pilote le stocke (contrat « format 1 », spec v98 1.5).
// Lecture seule : ce fichier ne parle jamais à la pompe, il relit ce qui a été écrit sur l'iPhone.

/// Un bolus lu dans l'historique de la pompe.
public struct PumpBolus: Codable, Equatable, Sendable {
    public var start: Date
    public var bolusType: Int
    public var wizard: Bool
    public var cause: Int
    public var programmed: Double
    public var delivered: Double
    public var extendedProgrammed: Double
    public var extendedMinutes: Double
    public var extendedDelivered: Double

    public init(start: Date, bolusType: Int, wizard: Bool, cause: Int, programmed: Double, delivered: Double,
                extendedProgrammed: Double, extendedMinutes: Double, extendedDelivered: Double) {
        self.start = start
        self.bolusType = bolusType
        self.wizard = wizard
        self.cause = cause
        self.programmed = programmed
        self.delivered = delivered
        self.extendedProgrammed = extendedProgrammed
        self.extendedMinutes = extendedMinutes
        self.extendedDelivered = extendedDelivered
    }
}

/// Un segment de basale terminé, avec la raison de sa fin.
public struct PumpBasalSegment: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var type: Int
    public var endReason: Int
    public var rate: Double
    public var delivered: Double
    public var percent: Int

    public init(start: Date, end: Date, type: Int, endReason: Int, rate: Double, delivered: Double, percent: Int) {
        self.start = start
        self.end = end
        self.type = type
        self.endReason = endReason
        self.rate = rate
        self.delivered = delivered
        self.percent = percent
    }

    /// Basale temporaire (types 6 et 7).
    public var isTemp: Bool { type == 6 || type == 7 }
    /// Fin par arrêt ou suspension décidés par la pompe (raisons 1 à 20).
    public var endedByPumpStop: Bool { (1...20).contains(endReason) }
}

/// Total du jour rapporté par la pompe.
public struct PumpDailyTotal: Codable, Equatable, Sendable {
    public var date: Date
    public var timeZoneOffset: Int
    public var minutes: Int
    public var total: Double
    public var basal: Double

    public init(date: Date, timeZoneOffset: Int, minutes: Int, total: Double, basal: Double) {
        self.date = date
        self.timeZoneOffset = timeZoneOffset
        self.minutes = minutes
        self.total = total
        self.basal = basal
    }
}

/// Une ligne du fichier d'historique : un enregistrement de la pompe.
public struct PumpRecord: Codable, Equatable, Sendable {
    public var format: Int
    public var patchId: Int
    public var sequence: Int
    public var type: Int
    public var readAt: Date
    /// Horloge du patch moins horloge de l'iPhone, en secondes ; nil si inconnu.
    public var clockOffset: Double?
    public var raw: String
    public var bolus: PumpBolus?
    public var basal: PumpBasalSegment?
    public var dailyTotal: PumpDailyTotal?

    public init(format: Int = 1, patchId: Int, sequence: Int, type: Int, readAt: Date, clockOffset: Double? = nil,
                raw: String = "", bolus: PumpBolus? = nil, basal: PumpBasalSegment? = nil,
                dailyTotal: PumpDailyTotal? = nil) {
        self.format = format
        self.patchId = patchId
        self.sequence = sequence
        self.type = type
        self.readAt = readAt
        self.clockOffset = clockOffset
        self.raw = raw
        self.bolus = bolus
        self.basal = basal
        self.dailyTotal = dailyTotal
    }
}

public final class PumpHistoryReader: @unchecked Sendable {
    /// Dossier de `GhostJournal.journalURL` + `pump-history`.
    public static var defaultDirectory: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("pump-history")
    }

    /// Dates en secondes depuis 1970, comme dans le fichier.
    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    public let directory: URL

    public init(directory: URL = PumpHistoryReader.defaultDirectory) {
        self.directory = directory
    }

    /// Enregistrements lus depuis `since` (date de lecture), tous fichiers, triés par (patch, séquence).
    public func records(since: Date) -> [PumpRecord] {
        all().filter { $0.readAt >= since }
    }

    /// Enregistrements dont l'événement (bolus, fin de segment de basale) date d'après `since`. Un enregistrement
    /// lu tard mais ancien est écarté : les doses de Loop de la même fenêtre ne le couvriraient pas (point 25).
    /// Sans bolus ni basale (activation, total du jour), la date de lecture sert.
    public func records(eventsSince since: Date) -> [PumpRecord] {
        all().filter { ($0.bolus?.start ?? $0.basal?.end ?? $0.readAt) >= since }
    }

    public func records(patchId: Int) -> [PumpRecord] {
        all().filter { $0.patchId == patchId }
    }

    private func all() -> [PumpRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = Self.decoder
        var result: [PumpRecord] = []
        for file in files where file.pathExtension == "jsonl" {
            guard let data = try? Data(contentsOf: file) else { continue }
            for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
                // Ligne illisible : sautée, jamais d'échec de toute la lecture.
                if let record = try? decoder.decode(PumpRecord.self, from: Data(line)) {
                    result.append(record)
                }
            }
        }
        return result.sorted { ($0.patchId, $0.sequence) < ($1.patchId, $1.sequence) }
    }
}
