import Foundation

// Quatrième relecture Codex (14/12) : « Envoyer le reste » et « Je vais manger » admis par l'émetteur attendent le
// résultat de la pompe. La demande est PERSISTÉE avec l'épisode, a son identifiant propre (jamais celui de l'épisode) et,
// sans réponse au bout de 5 min ou après un redémarrage, elle est traitée comme incertaine (épisode clos, aucun renvoi).

public struct PendingRemainder: Codable, Equatable, Sendable {
    public static let timeout: TimeInterval = RemainderGate.timeout

    public var id: UUID
    public var episodeID: UUID
    /// Proposition remise à l'émetteur ; la réponse n'est reconnue que si elle porte cet identifiant.
    public var proposalID: UUID?
    /// Raison de clôture à la livraison ; nil : l'épisode continue (reste d'un repas saisi). Incertain : toujours `.uncertain`.
    public var closeReason: AutoMealDosing.EndReason?
    public var title: String
    /// Dose demandée (affichage de la carte) ; nil : inconnue.
    public var units: Double?
    public var previousEstimate: Double?
    /// Nouvelle dose estimée du repas, appliquée dès que l'envoi est admis (nil : inchangée).
    public var newEstimate: Double?
    public var previousEnded: Date?
    public var previousEndReason: AutoMealDosing.EndReason?
    public var since: Date

    public init(id: UUID = UUID(), episodeID: UUID, proposalID: UUID? = nil, closeReason: AutoMealDosing.EndReason?,
                title: String, units: Double? = nil, previousEstimate: Double?, newEstimate: Double? = nil, previousEnded: Date?,
                previousEndReason: AutoMealDosing.EndReason?, since: Date) {
        self.id = id
        self.episodeID = episodeID
        self.proposalID = proposalID
        self.closeReason = closeReason
        self.title = title
        self.units = units
        self.previousEstimate = previousEstimate
        self.newEstimate = newEstimate
        self.previousEnded = previousEnded
        self.previousEndReason = previousEndReason
        self.since = since
    }

    /// Plus de 5 min sans réponse (ou horloge qui recule) : la demande a pu partir.
    public func isExpired(now: Date) -> Bool {
        now < since || now.timeIntervalSince(since) >= Self.timeout
    }

    /// Une réponse ne résout que sa propre demande.
    public func matches(proposalID other: UUID) -> Bool { proposalID == other }

    /// Une demande de reste est refusée tant qu'une autre attend, pour le même épisode.
    public static func blocksNewRequest(_ pending: PendingRemainder?, episodeID: UUID?) -> Bool {
        guard let pending else { return false }
        return episodeID == nil || pending.episodeID == episodeID
    }

    /// GLUCIPROTE: semi-fermée : aucune nouvelle intention tant qu'un reste (quel que soit l'épisode) attend la pompe.
    public static func blocksNewIntent(_ pending: PendingRemainder?) -> Bool { pending != nil }

    /// Semi-fermée : une intention de reste bloque un second reste tant que sa proposition n'est pas résolue
    /// (pas encore créée, ou toujours la proposition en cours). Sinon elle est périmée.
    public static func intentBlocks(_ intent: PendingRemainder?, episodeID: UUID, currentProposalID: UUID?) -> Bool {
        guard let intent, intent.episodeID == episodeID else { return false }
        return intent.proposalID == nil || intent.proposalID == currentProposalID
    }
}

/// Réservation du remplacement des glucides estimés : une réponse qui arrive après le délai (ou si l'horloge recule) est tardive.
public enum CarbReservationClock {
    public static func isExpired(since: Date, now: Date, timeout: TimeInterval) -> Bool {
        now < since || now.timeIntervalSince(since) >= timeout
    }
}

/// Entre la confirmation du remplacement des glucides et le rattachement à l'épisode (prise en charge), l'épisode reste
/// protégé : aucune clôture n'est rejouée avant `finish`. Le délai ne sert que de filet si le rattachement n'a jamais lieu.
public struct CarbAttachGate: Equatable, Sendable {
    public static let timeout: TimeInterval = 60
    public private(set) var since: Date?
    /// Identifie le verrou ouvert : un minuteur ne libère que son propre verrou.
    public private(set) var generation = 0
    public init() {}
    @discardableResult
    public mutating func begin(now: Date) -> Int { generation += 1; since = now; return generation }
    public mutating func finish() { since = nil }
    /// Libère seulement si `generation` est celle du verrou courant. Vrai si libéré.
    @discardableResult
    public mutating func finish(generation expected: Int) -> Bool {
        guard expected == generation, since != nil else { return false }
        since = nil
        return true
    }
    public func isHolding(now: Date) -> Bool {
        guard let since else { return false }
        return !CarbReservationClock.isExpired(since: since, now: now, timeout: Self.timeout)
    }
}

/// Reprise des repas saisis dans Gluciprote seule : pendant un épisode de repas actif, aucun glucide n'est ajouté à Loop
/// hors du chemin réservé (le repas est réessayé à la reprise suivante, jamais d'insuline ajoutée).
public enum MealImportPolicy {
    /// `appEstimateExists` nil : état illisible, dans le doute rien n'est ajouté.
    /// `fromAppEstimate` : origine du repas connue de l'app (repas lié à un épisode automatique). Une saisie de l'utilisateur ou une
    /// origine inconnue s'additionne toujours : la protection ne la vise jamais.
    public static func mayAddCarbs(episodeActive: Bool, appEstimateExists: Bool?, fromAppEstimate: Bool = true) -> Bool {
        guard fromAppEstimate else { return true }
        guard let appEstimateExists else { return false }
        return !(episodeActive || appEstimateExists)
    }
}

/// Résultat du remplacement des glucides : le verrou de rattachement ne s'ouvre que si l'écriture a réussi et que la
/// réservation était encore courante.
public enum CarbReplacementOutcome {
    public static func opensAttachLock(written: Bool, reservationCurrent: Bool) -> Bool { written && reservationCurrent }
}

/// Protection contre le doublon de glucides à la reprise des repas : durée dérivée de la fenêtre de reprise.
public enum EstimateProtection {
    /// Fenêtre de reprise des repas (miroir de `LoopMealImport.resumeWindow`, GlucoprotKit ne dépend pas de LoopV4Kit :
    /// le connecteur prend le maximum des deux durées, elles ne peuvent donc pas diverger vers le bas).
    public static let resumeWindow: TimeInterval = 8 * 3600
    public static let margin: TimeInterval = 3600
    public static var duration: TimeInterval { resumeWindow + margin }
    /// Plage prudente autour de l'heure du repas d'une estimation protégée (un épisode dure moins).
    public static let mealRange: TimeInterval = 3 * 3600
    /// Vrai si l'estimation de l'app protège encore : épisode actif (`ended` nil) ou clos depuis moins de `duration`.
    /// Un état persistant illisible protège pendant `duration` depuis le démarrage.
    public static func protects(ended: Date?, now: Date, duration: TimeInterval) -> Bool {
        guard let ended else { return true }
        return now < ended || now.timeIntervalSince(ended) < duration
    }
    public static func unreadableProtects(since: Date?, now: Date, duration: TimeInterval) -> Bool {
        guard let since else { return false }
        return protects(ended: since, now: now, duration: duration)
    }
}

/// Estimation de l'app protégée contre le doublon de glucides : ajoutée sans jamais remplacer une autre.
public struct ProtectedEstimate: Codable, Equatable, Sendable {
    /// Facultatif : la protection ne dépend pas de l'identifiant.
    public var entryID: UUID?
    /// Heure du repas concerné (nil : toute reprise est bloquée tant que la protection dure).
    public var mealDate: Date?
    /// Épisode réservé au moment de l'écriture (nil si inconnu).
    public var episodeID: UUID?
    public var date: Date
    public init(entryID: UUID?, episodeID: UUID?, date: Date, mealDate: Date? = nil) {
        self.entryID = entryID; self.episodeID = episodeID; self.date = date; self.mealDate = mealDate
    }
}

extension EstimateProtection {
    /// Ajoute `new` (sans doublon d'entrée), purge les entrées de plus de `duration`. Ne remplace jamais une autre entrée.
    public static func appending(_ list: [ProtectedEstimate]?, _ new: ProtectedEstimate, now: Date,
                                 duration: TimeInterval) -> [ProtectedEstimate] {
        var kept = (list ?? []).filter { protects(ended: $0.date, now: now, duration: duration) && (new.entryID == nil || $0.entryID != new.entryID) }
        kept.append(new)
        return kept
    }
    public static func listProtects(_ list: [ProtectedEstimate]?, now: Date, duration: TimeInterval) -> Bool {
        (list ?? []).contains { protects(ended: $0.date, now: now, duration: duration) }
    }
    /// Un repas à `mealDate` est bloqué par une protection active dont l'heure de repas est proche, ou inconnue.
    public static func listBlocks(_ list: [ProtectedEstimate]?, mealDate: Date?, now: Date, duration: TimeInterval) -> Bool {
        (list ?? []).contains {
            guard protects(ended: $0.date, now: now, duration: duration) else { return false }
            guard let protected = $0.mealDate, let mealDate else { return true }
            return abs(protected.timeIntervalSince(mealDate)) <= mealRange   // 3 h pile incluse, comme LateMealPolicy
        }
    }
}

/// Déduplication des glucides à la reprise : on ne compare qu'à des entrées de même origine.
public enum CarbEntryMatch {
    /// Repas de l'utilisateur : jamais rapproché d'une entrée Loop dont l'identifiant est une estimation de l'app ; sinon seulement
    /// une entrée strictement identique (heure à 1 min, glucides exacts). Repas d'origine estimée : seulement une entrée
    /// dont l'identifiant figure parmi les estimations de l'app (heure à 3 min, glucides à 0,5 g).
    public static func matches(entryID: UUID?, appEstimateIDs: Set<UUID>, fromAppEstimate: Bool,
                               timeDelta: TimeInterval, carbsDelta: Double) -> Bool {
        let isAppEntry = entryID.map { appEstimateIDs.contains($0) } ?? false
        if fromAppEstimate { return isAppEntry && abs(timeDelta) < 180 && abs(carbsDelta) < 0.5 }
        // Tolérance de 0,01 g voulue : elle absorbe les arrondis des nombres à virgule, et les glucides de l'utilisateur sont
        // saisis au gramme près, donc un écart d'au moins 0,01 g est toujours une autre saisie. Bornes strictes.
        return !isAppEntry && abs(timeDelta) < 60 && abs(carbsDelta) < 0.01
    }
}

/// GLUCIPROTE: doute sur un repas rapproché d'une entrée Loop existante (décision de conception : le dédoublonnage est
/// gardé, mais l'utilisateur est averti pour corriger lui-même les glucides dans Loop).
public enum CarbDuplicateDoubt {
    /// Il y a doute quand le rapprochement s'est fait sur une entrée d'origine inconnue : le repas n'est pas d'une estimation
    /// de l'app et l'identifiant de l'entrée n'est ni une estimation de l'app ni déjà rattaché à un repas Gluciprote
    /// (`attachedEntryIDs`). Un ré-import idempotent d'un repas déjà rattaché ne doit pas avertir. Le connecteur ne connaît
    /// pas toujours les rattachements : dans ce cas l'ensemble est vide et l'on avertit par prudence (une seule fois par repas).
    public static func isDoubtful(matchedEntryID: UUID?, appEstimateIDs: Set<UUID>, attachedEntryIDs: Set<UUID>,
                                  fromAppEstimate: Bool) -> Bool {
        if fromAppEstimate { return false }
        guard let id = matchedEntryID else { return true }
        return !appEstimateIDs.contains(id) && !attachedEntryIDs.contains(id)
    }

    /// Clé d'un repas déjà averti : minute du repas et glucides au dixième de gramme.
    public static func warningKey(mealDate: Date, carbs: Double) -> String {
        "\(Int((mealDate.timeIntervalSince1970 / 60).rounded(.down)))|\(Int((carbs * 10).rounded()))"
    }

    /// Ajoute `key` à la liste des avertissements (50 au plus, les plus anciens sortent). Renvoie `nil` si déjà averti.
    public static func recordingWarning(_ key: String, in keys: [String]) -> [String]? {
        if keys.contains(key) { return nil }
        return Array((keys + [key]).suffix(50))
    }

    public static func warningBody(carbs: Double, time: String) -> String {
        let text = String(format: "%.2f", carbs).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression).replacingOccurrences(of: ".", with: ",")
        return "Repas de \(text) g à \(time) non ajouté : une entrée identique existe déjà dans Loop. Vérifiez les glucides dans Loop et supprimez ou ajoutez l'entrée si besoin."
    }
}
