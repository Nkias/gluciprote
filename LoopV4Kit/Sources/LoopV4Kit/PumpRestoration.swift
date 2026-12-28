import Foundation

// Rétablissement d'un bolus que la vérification de la pompe avait remis à 0 U sans ligne de pompe (V106, lot L).
// Pur : rien n'est envoyé à la pompe, la décision ne concerne que le journal de Loop.
// Le rétablissement n'est permis que si l'historique de la pompe prouve la délivrance : exactement un bolus de pompe
// concordant en heure et en quantité. Dans le doute, refus, avec une phrase claire. Jamais automatique : seul le geste
// de l'utilisateur, derrière Face ID, y mène.

/// Pourquoi un rétablissement est refusé. Chaque raison a sa phrase (`PumpRestorationPolicy.text`).
public enum PumpRestorationRefusal: String, CaseIterable, Equatable, Sendable {
    // L'entrée du journal de la vérification.
    /// Pas une correction à 0 U sans ligne de pompe encore en place (vraie lecture de la pompe, autre statut).
    case notCandidate
    /// Correction déjà annulée : rétablir une seconde fois ne change rien.
    case cancelled
    /// Une écriture précédente reste à vérifier : jamais de nouvelle tentative.
    case pendingStorage
    /// La correction tracée dans le journal ne porte pas sur ce seul bolus.
    case correctionTraced
    /// Quantité de Loop sous le seuil de la vérification ou illisible.
    case tooSmall
    /// Une autre entrée du journal concerne la même dose de Loop ou la même ligne de pompe.
    case otherReading

    // La preuve de la pompe.
    case noPumpBolus
    case severalPumpBoluses
    /// Décalage d'horloge de l'enregistrement inconnu ou supérieur à `PumpCheck.clockTolerance`.
    case clockUnknown
    case nothingDelivered
    case differentUnits
    /// Un autre bolus de Loop de même quantité pourrait être celui que la pompe a délivré.
    case otherLoopBolus

    // Le journal des doses de Loop (raisons posées par l'app, jamais par la règle pure).
    /// Une dose de correction `verif-pompe-` existe déjà pour ce bolus : jamais de doublon.
    case correctionDoseExists
    case doseMissing
    case storageRefused
    /// Écriture réservée puis non confirmée : l'entrée reste bloquée.
    case unverified
    case unavailable
    case busy
    case notFound
}

/// Ce qui sera rétabli, avec la preuve de la pompe.
public struct PumpRestorationPlan: Equatable, Sendable {
    /// Identifiant de l'écart dans le journal de la vérification.
    public var entryID: String
    /// Dose de Loop à rétablir.
    public var loopDoseID: String
    /// Début du bolus selon Loop.
    public var start: Date
    /// Quantité rétablie : celle que Loop comptait.
    public var units: Double
    /// Ligne de pompe qui prouve la délivrance.
    public var patchId: Int
    public var sequence: Int
    /// Début du bolus selon la pompe, ramené à l'horloge de l'iPhone.
    public var pumpStart: Date
    /// Quantité délivrée selon la pompe (partie carrée comprise).
    public var pumpUnits: Double

    public init(entryID: String, loopDoseID: String, start: Date, units: Double, patchId: Int, sequence: Int,
                pumpStart: Date, pumpUnits: Double) {
        self.entryID = entryID
        self.loopDoseID = loopDoseID
        self.start = start
        self.units = units
        self.patchId = patchId
        self.sequence = sequence
        self.pumpStart = pumpStart
        self.pumpUnits = pumpUnits
    }

    /// Identifiant que la vérification donne à cette ligne de pompe (« p7-s12 »). Un écart né de la ligne elle-même
    /// le porte, comme la dose de correction `verif-pompe-p7-s12` qu'il aurait ajoutée.
    public var pumpLineID: String { "p\(patchId)-s\(sequence)" }
}

/// Verdict de la règle pour une entrée du journal.
public enum PumpRestoration: Equatable, Sendable {
    case restorable(PumpRestorationPlan)
    case refused(PumpRestorationRefusal)
}

/// Résultat d'un geste « Rétablir le bolus ».
public enum PumpRestorationOutcome: Equatable, Sendable {
    case restored(units: Double)
    case refused(PumpRestorationRefusal)
}

public enum PumpRestorationPolicy {
    private static let epsilon = 1e-9

    // MARK: - L'entrée du journal

    /// Correction à 0 U sans ligne de pompe, encore en place : l'écran y montre la preuve ou la phrase du refus.
    public static func concerns(_ entry: PumpCheckEntry) -> Bool {
        entry.discrepancy.hasNoBolusRecord && PumpCheckSettingsSection.isCorrected(entry)
    }

    public static func concernsAny(_ entries: [PumpCheckEntry]) -> Bool {
        entries.contains(where: concerns)
    }

    /// L'entrée elle-même permet un rétablissement ; la preuve de la pompe reste à lire (`verdict`).
    public static func isCandidate(_ entry: PumpCheckEntry) -> Bool {
        candidacy(entry) == nil
    }

    static func candidacy(_ entry: PumpCheckEntry) -> PumpRestorationRefusal? {
        let d = entry.discrepancy
        // Une vraie lecture de la pompe (numéro de ligne, quantité programmée) passe par « Annuler la correction ».
        guard d.hasNoBolusRecord, d.ambiguousMatch != true else { return .notCandidate }
        if entry.status == .undone || entry.undoneAt != nil { return .cancelled }
        if entry.pendingStorage != nil { return .pendingStorage }
        guard PumpCheckSettingsSection.isCorrected(entry), entry.resolvedByMatchAt == nil else { return .notCandidate }
        // Le journal doit tracer la réécriture de ce seul bolus : jamais une dose de correction ajoutée.
        guard let dose = d.loopDoseID, !dose.isEmpty, entry.correctionIDs == [dose] else { return .correctionTraced }
        guard d.loopUnits.isFinite, d.loopUnits >= PumpCheck.threshold - epsilon else { return .tooSmall }
        return nil
    }

    // MARK: - La preuve de la pompe

    /// Rétablissement permis seulement si l'historique de la pompe prouve la délivrance.
    /// - Parameters:
    ///   - records: tout l'historique de la pompe, tous patchs confondus.
    ///   - lines: journal de l'insuline (les autres bolus de Loop).
    ///   - journal: journal de la vérification (les autres écarts).
    public static func verdict(_ entry: PumpCheckEntry, records: [PumpRecord], lines: [InsulinLogEntry] = [],
                               journal: [PumpCheckEntry] = []) -> PumpRestoration {
        if let refusal = candidacy(entry) { return .refused(refusal) }
        let d = entry.discrepancy
        guard let dose = d.loopDoseID else { return .refused(.notCandidate) }

        // Tous les bolus de pompe proches de ce bolus. L'heure de la pompe est ramenée à celle de l'iPhone par le
        // décalage de l'enregistrement ; décalage inconnu : la fenêtre s'élargit de la tolérance, pour qu'un bolus à
        // l'heure incertaine compte toujours comme un doute.
        var near: [(record: PumpRecord, bolus: PumpBolus, start: Date, clockKnown: Bool)] = []
        for record in records {
            guard let bolus = record.bolus else { continue }
            if let offset = record.clockOffset, offset.isFinite {
                let start = bolus.start.addingTimeInterval(-offset)
                guard abs(start.timeIntervalSince(d.start)) < PumpCheck.matchWindow else { continue }
                near.append((record, bolus, start, abs(offset) <= PumpCheck.clockTolerance + epsilon))
            } else {
                guard abs(bolus.start.timeIntervalSince(d.start)) < PumpCheck.matchWindow + PumpCheck.clockTolerance
                else { continue }
                near.append((record, bolus, bolus.start, false))
            }
        }
        // Exactement un : une ligne lue deux fois n'est pas dédoublonnée, le doute suffit au refus.
        guard let proof = near.first else { return .refused(.noPumpBolus) }
        guard near.count == 1 else { return .refused(.severalPumpBoluses) }
        guard proof.clockKnown else { return .refused(.clockUnknown) }
        // Quantité délivrée, partie carrée comprise, au seuil de la vérification près.
        let delivered = proof.bolus.delivered + proof.bolus.extendedDelivered
        guard delivered.isFinite, delivered >= PumpCheck.threshold - epsilon else { return .refused(.nothingDelivered) }
        guard abs(delivered - d.loopUnits) < PumpCheck.threshold - epsilon else { return .refused(.differentUnits) }

        let plan = PumpRestorationPlan(entryID: entry.id, loopDoseID: dose, start: d.start, units: d.loopUnits,
                                       patchId: proof.record.patchId, sequence: proof.record.sequence,
                                       pumpStart: proof.start, pumpUnits: delivered)
        guard !hasConflictingEntry(plan, journal: journal) else { return .refused(.otherReading) }
        // Un autre bolus de Loop de même quantité, tout proche du bolus de pompe, pourrait être celui-là.
        let rival = lines.contains { line in
            guard line.kind == .bolus, line.id != dose, let units = line.units else { return false }
            return abs(units - d.loopUnits) < PumpCheck.threshold
                && abs(line.date.timeIntervalSince(proof.start)) < PumpCheck.matchWindow
        }
        guard !rival else { return .refused(.otherLoopBolus) }

        return .restorable(plan)
    }

    /// Une autre entrée du journal porte sur la même dose de Loop ou sur la même ligne de pompe : doute, donc refus
    /// (la ligne de pompe a pu donner lieu à une dose de correction : jamais de doublon). Relu au moment d'écrire.
    public static func hasConflictingEntry(_ plan: PumpRestorationPlan, journal: [PumpCheckEntry]) -> Bool {
        journal.contains { other in
            guard other.id != plan.entryID, other.discrepancy.kind == .bolus else { return false }
            if other.discrepancy.loopDoseID == plan.loopDoseID && other.resolvedByMatchAt == nil { return true }
            return other.id == plan.pumpLineID
                || (other.discrepancy.patchId == plan.patchId && other.discrepancy.sequence == plan.sequence)
        }
    }

    /// Le plan du rétablissement, nil s'il est refusé.
    public static func plan(_ entry: PumpCheckEntry, records: [PumpRecord], lines: [InsulinLogEntry] = [],
                            journal: [PumpCheckEntry] = []) -> PumpRestorationPlan? {
        if case .restorable(let plan) = verdict(entry, records: records, lines: lines, journal: journal) { return plan }
        return nil
    }

    /// Le plan est-il bien la preuve de cette entrée, encore rétablissable ? Garde du magasin de doses avant d'écrire.
    public static func planMatches(_ plan: PumpRestorationPlan, _ entry: PumpCheckEntry) -> Bool {
        let d = entry.discrepancy
        return isCandidate(entry) && plan.entryID == entry.id && plan.loopDoseID == d.loopDoseID && plan.start == d.start
            && plan.units == d.loopUnits && plan.pumpUnits.isFinite
            && abs(plan.pumpUnits - d.loopUnits) < PumpCheck.threshold - epsilon
            && abs(plan.pumpStart.timeIntervalSince(d.start)) < PumpCheck.matchWindow
    }

    /// Verdict de chaque correction à 0 U sans ligne de pompe encore en place (les autres entrées n'y figurent pas).
    public static func verdicts(journal: [PumpCheckEntry], records: [PumpRecord],
                                lines: [InsulinLogEntry]) -> [String: PumpRestoration] {
        let boluses = records.filter { $0.bolus != nil }
        let doses = lines.filter { $0.kind == .bolus }
        var result: [String: PumpRestoration] = [:]
        for entry in journal where concerns(entry) {
            result[entry.id] = verdict(entry, records: boluses, lines: doses, journal: journal)
        }
        return result
    }

    /// Les rétablissements possibles, du plus ancien au plus récent.
    public static func plans(_ verdicts: [String: PumpRestoration]) -> [PumpRestorationPlan] {
        verdicts.values.compactMap { verdict -> PumpRestorationPlan? in
            if case .restorable(let plan) = verdict { return plan }
            return nil
        }.sorted { ($0.start, $0.entryID) < ($1.start, $1.entryID) }
    }

    // MARK: - Phrases

    public static let buttonTitle = "Rétablir le bolus"
    public static let noInsulinText = "Aucune insuline n'est envoyée : seul le journal de Loop est rétabli."
    public static let reason = "Rétablir le bolus d'après la pompe"

    private static var window: String { "\(Int((PumpCheck.matchWindow / 60).rounded())) min" }

    private static func units(_ value: Double) -> String { "\(LoopActions.number(value)) U" }

    /// « La pompe a délivré 2,5 U le 3 novembre à 12 h 30 : le bolus peut être rétabli. » Le jour y figure : plusieurs
    /// bolus de jours différents peuvent être à rétablir.
    public static func proofText(_ plan: PumpRestorationPlan, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM"
        return "La pompe a délivré \(units(plan.pumpUnits)) le \(formatter.string(from: plan.pumpStart)) "
            + "à \(PumpCheckPolicy.hour(plan.pumpStart, timeZone)) : le bolus peut être rétabli."
    }

    /// « Rétablir les 3 bolus (7,5 U) »
    public static func allTitle(_ plans: [PumpRestorationPlan]) -> String {
        "Rétablir les \(plans.count) bolus (\(units(plans.reduce(0) { $0 + $1.units })))"
    }

    public static func allReason(_ plans: [PumpRestorationPlan]) -> String {
        "Rétablir \(plans.count) bolus d'après la pompe"
    }

    public static func text(_ refusal: PumpRestorationRefusal) -> String {
        switch refusal {
        case .notCandidate:
            return "Cette ligne n'est pas une correction à 0 U sans ligne de pompe encore en place : rien à rétablir."
        case .cancelled:
            return "Cette correction est déjà annulée : rien n'a changé."
        case .pendingStorage:
            return "Une écriture précédente reste à vérifier pour ce bolus : aucune nouvelle écriture n'est tentée."
        case .correctionTraced:
            return "La correction tracée dans le journal ne porte pas sur ce seul bolus : rétablissement refusé pour éviter un doublon."
        case .tooSmall:
            return "La quantité que Loop comptait est trop faible ou illisible : rien n'est rétabli."
        case .otherReading:
            return "Une autre lecture de la pompe concerne déjà ce bolus : rétablissement refusé, à vérifier dans le journal."
        case .noPumpBolus:
            return "L'historique de la pompe ne contient aucun bolus à moins de \(window) de celui-ci : rien n'est rétabli."
        case .severalPumpBoluses:
            return "L'historique de la pompe contient plusieurs bolus à moins de \(window) de celui-ci : rétablissement refusé."
        case .clockUnknown:
            return "L'horloge de la pompe était inconnue ou décalée de plus de \(window) à cette lecture : rétablissement refusé."
        case .nothingDelivered:
            return "La pompe n'indique aucune insuline délivrée pour ce bolus : rien n'est rétabli."
        case .differentUnits:
            return "La pompe indique une quantité différente de celle que Loop comptait : rétablissement refusé."
        case .otherLoopBolus:
            return "Un autre bolus de Loop de même quantité est à moins de \(window) de ce bolus de pompe : rétablissement refusé."
        case .correctionDoseExists:
            return "Une dose de correction existe déjà dans Loop pour ce bolus : rétablissement refusé pour éviter un doublon."
        case .doseMissing:
            return "Ce bolus n'est plus dans le journal des doses de Loop : rien n'a été modifié."
        case .storageRefused:
            return "Le journal des doses de Loop ne permet pas ce rétablissement : rien n'a été modifié."
        case .unverified:
            return "Rétablissement non vérifié : le journal des doses doit être contrôlé. Aucune nouvelle écriture n'est tentée."
        case .unavailable:
            return "Rétablissement indisponible pour l'instant : rien n'a été modifié."
        case .busy:
            return "Un rétablissement est déjà en cours pour ce bolus : rien de plus n'est lancé."
        case .notFound:
            return "Cet écart n'est plus dans le journal de la vérification : rien n'a été modifié."
        }
    }

    public static func text(_ outcome: PumpRestorationOutcome) -> String {
        switch outcome {
        case .restored(let units): return "Bolus de \(Self.units(units)) rétabli. Aucune insuline n'a été envoyée."
        case .refused(let refusal): return text(refusal)
        }
    }

    /// Bilan de « Rétablir les N bolus » : ce qui a été rétabli, ce qui a été refusé et pourquoi.
    public static func summary(_ outcomes: [PumpRestorationOutcome]) -> String {
        var restored = 0, total = 0.0
        var refusals: [PumpRestorationRefusal] = []
        for outcome in outcomes {
            switch outcome {
            case .restored(let units):
                restored += 1
                total += units
            case .refused(let refusal):
                refusals.append(refusal)
            }
        }
        guard !outcomes.isEmpty else { return "Aucun bolus à rétablir : rien n'a changé." }
        let refused = "\(refusals.count) refusé\(refusals.count > 1 ? "s" : "")"
        guard restored > 0 else { return "Aucun bolus rétabli, \(refused). " + (refusals.first.map(text) ?? "") }
        let done = "\(restored) bolus rétabli\(restored > 1 ? "s" : "") (\(units(total)))"
        guard let first = refusals.first else { return "\(done). Aucune insuline n'a été envoyée." }
        return "\(done) et \(refused). \(text(first)) Aucune insuline n'a été envoyée."
    }
}
