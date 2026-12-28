import Foundation

// Journal de la vérification de la pompe : écarts trouvés, état de l'observation, notifications dues.
// Fichier illisible : mis de côté, jamais écrasé (même règle que `DebriefStore`).

public struct PumpCheckEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case observed, corrected, awaitingConfirmation, confirmed, declined, undone
    }

    public var discrepancy: PumpCheckDiscrepancy
    public var detectedAt: Date
    public var action: PumpCheckAction
    public var status: Status
    public var resolvedByMatchAt: Date?
    public enum LocalWrite: String, Codable, Sendable { case correction, undo }
    public var pendingStorage: LocalWrite?
    public var displayNotice: String {
        if let pendingStorage {
            return pendingStorage == .undo
                ? "Annulation locale non vérifiée. Le journal des doses doit être contrôlé."
                : "Correction locale non vérifiée. Le journal des doses doit être contrôlé."
        }
        if resolvedByMatchAt != nil { return "La relecture a retrouvé une concordance. Aucune dose modifiée." }
        if discrepancy.ambiguousMatch == true || discrepancy.pausedByBolus == true {
            return PumpCheckPolicy.text(discrepancy, observation: true, timeZone: .current)
        }
        if discrepancy.hasNoBolusRecord {
            if appliedAt != nil {
                // (V106, lot L) Correction annulée ou bolus rétabli : plus rien à vérifier.
                return undoneAt == nil ? "Ligne de pompe absente lors du contrôle. Vérifier la correction antérieure."
                                       : "Ligne de pompe absente lors du contrôle. La correction antérieure a été annulée."
            }
            return PumpCheckPolicy.text(discrepancy, observation: true, timeZone: .current)
        }
        return noticeText
    }
    /// Une lecture explicite prévaut sur la première absence, quel que soit l'ordre du journal.
    public static func latestReading(for dose: String, in entries: [PumpCheckEntry]) -> PumpCheckEntry? {
        let eligible = entries.filter { $0.discrepancy.loopDoseID == dose && $0.resolvedByMatchAt == nil }
        let known = eligible.filter { !$0.discrepancy.blocksCorrection }
        return (known.isEmpty ? eligible : known).max { $0.detectedAt < $1.detectedAt }
    }
    public var noticeText: String
    public var deliverAt: Date
    public var notifiedAt: Date?
    public var confirmedAt: Date?
    public var appliedAt: Date?
    public var undoneAt: Date?
    public var correctionIDs: [String]

    /// Identifiant de l'écart : un écart revu à la lecture suivante n'est jamais compté deux fois.
    public var id: String { discrepancy.id }

    public init(discrepancy: PumpCheckDiscrepancy, detectedAt: Date, action: PumpCheckAction, status: Status,
                noticeText: String, deliverAt: Date, notifiedAt: Date? = nil, confirmedAt: Date? = nil,
                appliedAt: Date? = nil, undoneAt: Date? = nil, correctionIDs: [String] = []) {
        self.discrepancy = discrepancy
        self.detectedAt = detectedAt
        self.action = action
        self.status = status
        self.noticeText = noticeText
        self.deliverAt = deliverAt
        self.notifiedAt = notifiedAt
        self.confirmedAt = confirmedAt
        self.appliedAt = appliedAt
        self.undoneAt = undoneAt
        self.correctionIDs = correctionIDs
    }
}

public final class PumpCheckJournal: @unchecked Sendable {
    public static let retentionDays = 365.0

    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("pump-check.json")
    }

    public static let shared = PumpCheckJournal(fileURL: PumpCheckJournal.defaultURL)

    private struct State: Codable {
        var startedAt: Date?
        var matchedPatches: Set<Int> = []
        var lastSuccessfulCheck: Date?
        var entries: [PumpCheckEntry] = []
    }

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public var startedAt: Date? { read().startedAt }
    public var matchedPatches: Set<Int> { read().matchedPatches }
    public var lastSuccessfulCheck: Date? { read().lastSuccessfulCheck }
    public var entries: [PumpCheckEntry] { read().entries }

    /// Pose `startedAt` une seule fois, ajoute les patchs concordés, note la lecture réussie.
    public func noteRead(_ result: PumpCheckResult, now: Date) {
        mutate { state in
            if state.startedAt == nil { state.startedAt = now }
            state.matchedPatches.formUnion(result.matchedPatches)
            state.lastSuccessfulCheck = now
            // Une relecture contradictoire du même événement invalide la demande non appliquée.
            // Les traces de confirmation de l'utilisateur sont conservées.
            for i in state.entries.indices {
                let prior = state.entries[i]
                guard prior.pendingStorage == nil, prior.discrepancy.kind == .bolus, !prior.discrepancy.blocksCorrection,
                      prior.appliedAt == nil, prior.undoneAt == nil, prior.correctionIDs.isEmpty,
                      prior.status == .awaitingConfirmation || prior.status == .confirmed
                        || (prior.status == .observed && prior.action == .correctNow),
                      result.discrepancies.contains(where: { $0.id == prior.id }),
                      !result.confirmsCurrentBolus(prior.discrepancy) else { continue }
                state.entries[i].discrepancy.ambiguousMatch = true
                state.entries[i].status = .observed
                state.entries[i].action = .observeOnly
            }
            // Le bolus peut être lu après la basale (synchronisation en cours) : la demande déjà créée est alors close.
            if !result.clockSkewed {
                let paused = result.discrepancies.filter { $0.pausedByBolus == true }
                for i in state.entries.indices {
                    let e = state.entries[i]
                    guard e.status == .awaitingConfirmation, e.confirmedAt == nil, e.appliedAt == nil, e.undoneAt == nil,
                          e.correctionIDs.isEmpty,
                          paused.contains(where: { $0.id == e.id && $0.pumpUnits == e.discrepancy.pumpUnits }) else { continue }
                    Self.closePaused(&state.entries[i], at: now)
                }
            }
            // Ne clôturer que les demandes sans ligne de pompe qui ont ensuite été
            // rapprochées sans ambiguïté. Garder la trace initiale et les choix explicites.
            if !result.clockSkewed {
                let conflicts = Set(result.discrepancies.compactMap(\.loopDoseID))
                let matches = Dictionary(grouping: result.concordant, by: { $0 })
                for i in state.entries.indices {
                    let e = state.entries[i]
                    guard ((e.status == .awaitingConfirmation && e.action == .askConfirmation)
                            || (e.status == .observed && e.action == .observeOnly)),
                          e.resolvedByMatchAt == nil, e.discrepancy.hasNoBolusRecord, e.detectedAt <= now,
                          e.confirmedAt == nil, e.appliedAt == nil, e.undoneAt == nil,
                          e.correctionIDs.isEmpty, let id = e.discrepancy.loopDoseID,
                          !conflicts.contains(id), matches[id]?.count == 1,
                          let proof = result.evidence[id], proof.dose.id == id,
                          proof.readAt > e.detectedAt, proof.readAt <= now,
                          proof.dose.units == e.discrepancy.loopUnits,
                          abs(proof.dose.start.timeIntervalSince(e.discrepancy.start)) < 0.001 else { continue }
                    state.entries[i].status = .observed
                    state.entries[i].resolvedByMatchAt = now
                }
            }
            Self.purge(&state, reference: now)
        }
    }

    /// Ajoute les écarts nouveaux (par identifiant) et rend seulement ceux-là.
    @discardableResult
    public func add(_ newEntries: [PumpCheckEntry]) -> [PumpCheckEntry] {
        var added: [PumpCheckEntry] = []
        mutate { state in
            var known = Set(state.entries.map(\.id))
            for entry in newEntries where known.insert(entry.id).inserted {
                state.entries.append(entry)
                added.append(entry)
            }
            if let reference = newEntries.map(\.detectedAt).max() { Self.purge(&state, reference: reference) }
        }
        return added
    }

    /// Inscrire et relire l'intention avant une écriture dans une autre base.
    /// Après interruption, aucune nouvelle tentative tant que le résultat reste inconnu.
    public func reserveStorage(_ entry: PumpCheckEntry, operation: PumpCheckEntry.LocalWrite) -> Bool {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                  var state = try? Self.decoder().decode(State.self, from: data),
                  let index = state.entries.firstIndex(where: { $0.id == entry.id }),
                  state.entries[index] == entry,
                  let id = entry.discrepancy.loopDoseID, !id.isEmpty,
                  entry.discrepancy.kind == .bolus, entry.discrepancy.direction == .less,
                  !entry.discrepancy.blocksCorrection, entry.discrepancy.sequence != nil,
                  entry.pendingStorage == nil, entry.undoneAt == nil,
                  !state.entries.contains(where: { $0.pendingStorage != nil && $0.discrepancy.loopDoseID == id })
            else { return false }
            switch operation {
            case .correction:
                guard entry.status == .confirmed, entry.confirmedAt != nil, entry.appliedAt == nil else { return false }
            case .undo:
                guard entry.status == .corrected || (entry.status == .confirmed && entry.appliedAt != nil),
                      entry.correctionIDs == [id] else { return false }
            }
            state.entries[index].pendingStorage = operation
            state.entries[index].status = .observed
            state.entries[index].action = .observeOnly
            state.entries[index].notifiedAt = nil
            guard let bytes = try? Self.encoder().encode(state) else { return false }
            do {
                try bytes.write(to: fileURL, options: .atomic)
                return try Data(contentsOf: fileURL) == bytes
            } catch { return false }
        }
    }

    /// Réserver le rétablissement d'un bolus remis à 0 U sans ligne de pompe (V106, lot L) : même inscription et même
    /// relecture que `reserveStorage`, pour les seules entrées que `PumpRestorationPolicy.isCandidate` accepte (celles
    /// que `reserveStorage` refuse toujours). Le marqueur est celui de l'annulation (`.undo`) : le fichier reste
    /// lisible par la version précédente. Après interruption, aucune nouvelle tentative.
    public func reserveRestoration(_ entry: PumpCheckEntry) -> Bool {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                  var state = try? Self.decoder().decode(State.self, from: data),
                  let index = state.entries.firstIndex(where: { $0.id == entry.id }),
                  state.entries[index] == entry,
                  PumpRestorationPolicy.isCandidate(entry),
                  let id = entry.discrepancy.loopDoseID,
                  !state.entries.contains(where: { $0.pendingStorage != nil && $0.discrepancy.loopDoseID == id })
            else { return false }
            state.entries[index].pendingStorage = .undo
            state.entries[index].status = .observed
            state.entries[index].action = .observeOnly
            state.entries[index].notifiedAt = nil
            guard let bytes = try? Self.encoder().encode(state) else { return false }
            do {
                try bytes.write(to: fileURL, options: .atomic)
                return try Data(contentsOf: fileURL) == bytes
            } catch { return false }
        }
    }

    public func update(id: String, _ change: (inout PumpCheckEntry) -> Void) {
        mutate { state in
            guard let index = state.entries.firstIndex(where: { $0.id == id }) else { return }
            change(&state.entries[index])
        }
    }

    /// Notifications à envoyer : heure de livraison passée, pas encore notifiées.
    public func dueNotices(now: Date) -> [PumpCheckEntry] {
        entries.filter { $0.resolvedByMatchAt == nil && $0.discrepancy.pausedByBolus != true && $0.notifiedAt == nil && $0.deliverAt <= now }.sorted { $0.deliverAt < $1.deliverAt }
    }

    /// Corrections confirmées par l'utilisateur dont l'heure d'application (6 h la nuit) est passée.
    public func dueCorrections(now: Date, timeZone: TimeZone = .current) -> [PumpCheckEntry] {
        entries.filter { entry in
            guard !entry.discrepancy.blocksCorrection, entry.status == .confirmed, entry.appliedAt == nil, let confirmedAt = entry.confirmedAt else { return false }
            return PumpCheckPolicy.applyAt(confirmedAt: confirmedAt, timeZone: timeZone) <= now
        }
    }

    /// « Revenir en observation » : une nouvelle semaine.
    public func restartObservation(now: Date) {
        mutate { $0.startedAt = now }
    }

    // MARK: - Fichier

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys   // (V104) deux états égaux donnent les mêmes octets
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private static func purge(_ state: inout State, reference: Date) {
        let limit = reference.addingTimeInterval(-retentionDays * 86_400)
        state.entries.removeAll { $0.pendingStorage == nil && $0.detectedAt < limit }
    }

    private func read() -> State {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL) else { return State() }
            return (try? Self.decoder().decode(State.self, from: data)) ?? State()
        }
    }

    private func mutate(_ change: (inout State) -> Void) {
        lock.withLock {
            var state = State()
            var unreadable = false
            if let data = try? Data(contentsOf: fileURL) {
                if let decoded = try? Self.decoder().decode(State.self, from: data) {
                    state = decoded
                } else {
                    unreadable = true
                    // Illisible : mis de côté, jamais écrasé sans copie. Copie impossible : on n'écrit rien.
                    let stamp = SafeNumbers.int(Date().timeIntervalSince1970).map(String.init) ?? UUID().uuidString
                    let aside = fileURL.deletingPathExtension().appendingPathExtension("illisible-\(stamp).json")
                    guard (try? data.write(to: aside, options: .withoutOverwriting)) != nil else { return }
                }
            }
            // (V104) Rien ne change : rien n'est écrit. Un fichier illisible est toujours réécrit.
            let before = try? Self.encoder().encode(state)
            change(&state)
            let after = try? Self.encoder().encode(state)
            if !unreadable, let before, before == after { return }
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? after?.write(to: fileURL, options: .atomic)
        }
    }
}

extension PumpCheckJournal {
    /// Demandes en attente que l'historique complet de la pompe peut clore (bolus sans ligne, basale en moins).
    public var reviewableIDs: Set<String> {
        Set(entries.filter {
            $0.status == .awaitingConfirmation && ($0.discrepancy.hasNoBolusRecord
                || ($0.discrepancy.kind == .basal && $0.discrepancy.direction == .less))
        }.map(\.id))
    }

    /// Demandes de basale déjà en attente et expliquées par un bolus : passées en observation. Aucune dose modifiée,
    /// aucune réponse de l'utilisateur touchée.
    public func resolvePausedBasal(records: [PumpRecord], now: Date) {
        let byEvent = Dictionary(grouping: records.filter { $0.basal != nil }) { "\($0.patchId)-\($0.sequence)" }
        let explained = Set(entries.filter { e in
            let d = e.discrepancy
            guard e.status == .awaitingConfirmation, d.kind == .basal, d.direction == .less, let sequence = d.sequence,
                  let found = byEvent["\(d.patchId)-\(sequence)"], found.count == 1,
                  let basal = found[0].basal, abs(basal.delivered - d.pumpUnits) < 1e-9 else { return false }
            return PumpCheck.pausedByBolus(found[0], believed: d.loopUnits, records: records)
        }.map(\.id))
        guard !explained.isEmpty else { return }
        mutate { state in
            for i in state.entries.indices {
                let e = state.entries[i]
                guard explained.contains(e.id), e.status == .awaitingConfirmation, e.confirmedAt == nil,
                      e.appliedAt == nil, e.undoneAt == nil, e.correctionIDs.isEmpty else { continue }
                Self.closePaused(&state.entries[i], at: now)
            }
        }
    }

    /// Passe en observation, notification considérée comme faite (un retour à une version antérieure n'en envoie aucune).
    static func closePaused(_ entry: inout PumpCheckEntry, at now: Date) {
        entry.discrepancy.pausedByBolus = true
        entry.status = .observed
        entry.action = .observeOnly
        entry.notifiedAt = entry.notifiedAt ?? now
    }

    /// Révision documentaire des demandes de comparaison sorties de la période.
    /// Les choix explicites et les doses de Loop ne sont jamais modifiés.
    public func resolveBoundaryEvidence(records: [PumpRecord], lines: [InsulinLogEntry], now: Date) {
        let boluses = lines.filter { $0.kind == .bolus }
        let byID = Dictionary(grouping: boluses, by: \.id)
        let candidates = records.filter { $0.bolus != nil }
        var proofs: [String: PumpCheckDiscrepancy] = [:]
        for e in entries {
            let d = e.discrepancy
            guard e.status == .awaitingConfirmation, e.action == .askConfirmation,
                  d.hasNoBolusRecord, e.detectedAt <= now, d.loopUnits.isFinite, d.loopUnits > 0,
                  (-PumpCheck.matchWindow...PumpCheck.matchWindow).contains(e.detectedAt.timeIntervalSince(d.start) - 48 * 3600),
                  // La fausse alerte a pu effacer la mention « confirmé » du journal : la preuve exigée ici est la
                  // ligne de la pompe elle-même (plus bas : unique, quantité exacte, lue avant l'alerte).
                  let id = d.loopDoseID, let versions = byID[id],
                  versions.allSatisfy({ line in
                      !line.declared && line.simulator != true && line.removedFromLoop == nil
                      && abs(line.date.timeIntervalSince(d.start)) < 0.001 && line.units == d.loopUnits
                      && (line.pump == nil || line.pump?.confirmed == true || line.pump?.hasNoBolusRecord == true)
                  }) else { continue }
            let matches = candidates.filter { record in
                guard let b = record.bolus, let shift = record.clockOffset,
                      shift.isFinite, abs(shift) <= PumpCheck.clockTolerance,
                      record.readAt <= e.detectedAt else { return false }
                let date = b.start.addingTimeInterval(-shift)
                return abs(date.timeIntervalSince(d.start)) < PumpCheck.matchWindow
                    && abs(b.delivered + b.extendedDelivered - d.loopUnits) < 0.000001
            }
            guard matches.count == 1, let record = matches.first, let bolus = record.bolus,
                  let shift = record.clockOffset else { continue }
            let time = bolus.start.addingTimeInterval(-shift)
            let contenders = Set(boluses.compactMap { line -> String? in
                guard let value = line.units, abs(value - d.loopUnits) < PumpCheck.threshold,
                      abs(line.date.timeIntervalSince(time)) < PumpCheck.matchWindow else { return nil }
                return line.id
            })
            if contenders == [id] { proofs[e.id] = d }
        }
        guard !proofs.isEmpty else { return }
        mutate { state in
            for i in state.entries.indices {
                let e = state.entries[i]
                guard proofs[e.id] == e.discrepancy,
                      e.action == .askConfirmation, e.status == .awaitingConfirmation,
                      e.appliedAt == nil, e.confirmedAt == nil, e.undoneAt == nil,
                      e.correctionIDs.isEmpty else { continue }
                state.entries[i].status = .observed
                state.entries[i].resolvedByMatchAt = now
            }
        }
    }
}
