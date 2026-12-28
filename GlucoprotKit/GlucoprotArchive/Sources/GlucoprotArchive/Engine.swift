import CryptoKit
import Foundation

/// Contenu d'un lot, avant compression et chiffrement.
public struct ArchivePayload: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    public var schema = currentSchema
    public var source: String
    /// Curseur de la source après ce lot : la collecte suivante repart d'ici. Il est écrit dans le lot lui-même,
    /// il avance donc exactement quand le lot est écrit de manière durable.
    public var cursor: String?
    public var events: [ArchiveEvent]
    /// Raison donnée par la source quand la période de ce lot n'a pas pu être lue en entier : l'archive garde
    /// elle-même la trace d'une couverture incomplète.
    public var incomplete: String?

    public init(source: String, cursor: String?, events: [ArchiveEvent], incomplete: String? = nil) {
        self.source = source
        self.cursor = cursor
        self.events = events
        self.incomplete = incomplete
    }

    /// Refuse un contenu d'un schéma inconnu plutôt que de le lire de travers.
    static func decode(_ data: Data) throws -> ArchivePayload {
        struct Probe: Decodable { var schema: Int }
        guard let probe = try? ArchiveJSON.decoder.decode(Probe.self, from: data) else {
            throw ArchiveError.malformed("contenu du lot illisible")
        }
        // Le schéma est lu seul d'abord : un schéma futur est nommé, même si sa forme a changé.
        guard probe.schema == currentSchema else { throw ArchiveError.malformed("schéma de contenu inconnu (\(probe.schema))") }
        guard let payload = try? ArchiveJSON.decoder.decode(ArchivePayload.self, from: data) else {
            throw ArchiveError.malformed("contenu du lot illisible")
        }
        return payload
    }
}

public struct ArchiveStatus: Sendable {
    let enabled: Set<ArchiveDestinationID>
    let tested: Set<ArchiveDestinationID>
    public let recoveryConfirmed: Bool
    public let lots: [ArchiveLot]
    let success: [String: Date]
    let errors: [String: String]
    /// Sources dont la couverture est incomplète, avec la raison.
    public let coverageWarnings: [String: String]

    public var anyEnabled: Bool { !enabled.isEmpty }
    public func isEnabled(_ d: ArchiveDestinationID) -> Bool { enabled.contains(d) }
    public func isTested(_ d: ArchiveDestinationID) -> Bool { tested.contains(d) }
    public func pending(_ d: ArchiveDestinationID) -> Int { lots.filter { $0[d].verifiedAt == nil }.count }
    public func lastSuccess(_ d: ArchiveDestinationID) -> Date? { success[d.rawValue] }
    public func lastError(_ d: ArchiveDestinationID) -> String? { errors[d.rawValue] }
    public func state(of lot: ArchiveLot) -> ArchiveLotState { lot.state(enabled: enabled) }
}

public struct ArchiveSample: Sendable {
    public let eventCount: Int
    public let periodStart: Date
    public let periodEnd: Date
    /// Lots contrôlés avant la relecture (ordre, absence de trou, empreintes, manifeste).
    public let lots: Int
    /// Lots déchiffrés et authentifiés pendant ce contrôle.
    public let authenticated: Int
}

/// Moteur d'archivage. Il ne fait rien tant qu'aucune destination n'est activée, et n'est appelé que par son écran :
/// ni la boucle, ni les bolus, ni la pompe ne le connaissent. Il lit ses sources sans rien y modifier et n'écrit
/// que dans son dossier. Il ne supprime jamais rien : un fichier douteux est mis à part.
public actor ArchiveEngine {
    public static let batchLimit = 500
    /// Garde-fou : lots écrits par source et par passage. Une source qui n'avancerait pas ne remplit pas le disque ;
    /// le reste part au passage suivant.
    public static let defaultLotsPerPass = 100
    static let lotsName = "lots"
    /// Fichiers de lot inconnus de la file et qui ne la prolongent pas : gardés à part.
    static let asideName = "hors-suite"

    private let folder: URL
    private let sources: [ArchiveSource]
    private let drive: ArchiveDestination
    private let keys: ArchiveKeyStore
    private let now: @Sendable () -> Date
    private let lotsPerPass: Int
    private var running = false

    public init(folder: URL, sources: [ArchiveSource], drive: ArchiveDestination, keys: ArchiveKeyStore,
                lotsPerPass: Int = ArchiveEngine.defaultLotsPerPass, now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.sources = sources
        self.drive = drive
        self.keys = keys
        self.lotsPerPass = lotsPerPass
        self.now = now
    }

    private var stateURL: URL { folder.appendingPathComponent(ArchiveStateFile.name) }
    private var lotsURL: URL { folder.appendingPathComponent(Self.lotsName, isDirectory: true) }
    private func load() throws -> ArchiveState { try ArchiveStateFile.load(stateURL) }

    /// Relit, modifie et enregistre sans suspension : deux appels ne s'écrasent jamais. Rien n'est écrit si rien ne change.
    private func update(_ change: (inout ArchiveState) throws -> Void) throws {
        let old = try load()
        var state = old
        try change(&state)
        if state != old { try ArchiveStateFile.save(state, to: stateURL) }
    }

    private func currentKeyID() throws -> String? {
        try keys.currentKey().map { ArchiveFormat.hex(ArchiveFormat.keyID($0)) }
    }

    /// Pour une ligne de réglage : vrai si une destination est activée. Seul le fichier d'état est lu : ni source,
    /// ni trousseau, et rien n'est écrit. Une file absente ou illisible donne faux, l'écran d'archivage dit l'erreur.
    public func anyDestinationEnabled() -> Bool {
        (try? load())?.enabled.isEmpty == false
    }

    public func status() throws -> ArchiveStatus {
        let state = try load()
        let current = try currentKeyID()
        return ArchiveStatus(enabled: state.enabled, tested: state.tested,
                             recoveryConfirmed: current != nil && current == state.confirmedKeyID,
                             lots: state.lots, success: state.lastSuccess, errors: state.lastError,
                             coverageWarnings: state.warnings)
    }

    // MARK: Clés

    /// Codes de toutes les clés, la courante d'abord. La première clé est créée ici. L'écran n'appelle cette
    /// fonction qu'après une authentification locale, et ne garde les codes qu'en mémoire.
    public func recoveryCodes() throws -> [String] {
        let current = try keys.currentKey() ?? keys.createKey()
        return ([current] + (try keys.allKeys()).filter { $0 != current }).map(RecoveryCode.encode)
    }

    /// Le propriétaire ressaisit le code courant : preuve qu'il l'a noté et que le code redonne bien la clé.
    public func confirmRecovery(_ code: String) throws {
        let key = try RecoveryCode.decode(code)
        guard let current = try keys.currentKey(), key == current else {
            throw ArchiveError.malformed("ce code n'est pas celui de la clé actuelle")
        }
        try update { $0.confirmedKeyID = ArchiveFormat.hex(ArchiveFormat.keyID(key)) }
    }

    /// Nouvelle clé. L'ancienne reste dans le trousseau pour ses lots. La collecte reste suspendue tant que le
    /// code de la nouvelle clé n'est pas confirmé.
    public func rotateKey() throws {
        try keys.createKey()
    }

    // MARK: Destinations

    /// Bouton « Tester ». Une destination ne s'active qu'après un test réussi. Pour le Mac, la copie est tirée par
    /// le Mac : on vérifie ici, en mémoire, que la clé chiffre puis relit un contenu fictif.
    public func test(_ destination: ArchiveDestinationID) async throws -> String {
        let message: String
        switch destination {
        case .drive:
            try await drive.test()
            message = "Google Drive répond."
        case .mac:
            guard try status().recoveryConfirmed, let key = try keys.currentKey() else { throw ArchiveError.recoveryNotConfirmed }
            let sample = Data("Essai fictif d'archivage.".utf8)
            let sealed = try ArchiveFormat.seal(sample, key: key, batchID: .random(), sequence: 1,
                                                previousDigest: ArchiveFormat.firstDigest, source: "essai", createdAt: now())
            guard try ArchiveFormat.open(sealed, key: key) == sample else { throw ArchiveError.authentication }
            message = "Le chiffrement et la relecture fonctionnent sur cet iPhone. La copie elle-même se fait depuis le Mac, qui vient chercher les lots."
        }
        try update { $0.tested.insert(destination) }
        return message
    }

    public func setEnabled(_ destination: ArchiveDestinationID, _ on: Bool) throws {
        if on {
            let status = try status()
            guard status.recoveryConfirmed else { throw ArchiveError.recoveryNotConfirmed }
            guard status.isTested(destination) else { throw ArchiveError.notTested }
        }
        // Désactiver ne supprime aucune archive.
        try update { if on { $0.enabled.insert(destination) } else { $0.enabled.remove(destination) } }
    }

    // MARK: Synchronisation

    /// `ignoringDelays` : vrai pour le bouton « Synchroniser maintenant » (geste explicite), qui n'attend pas le
    /// délai progressif d'un nouvel essai. Un passage automatique, le jour où il existera, le respectera.
    @discardableResult
    public func synchronize(ignoringDelays: Bool = false) async throws -> ArchiveStatus {
        guard !running else { throw ArchiveError.busy }
        running = true
        defer { running = false }
        try applyMacReceipts()
        guard !(try load()).enabled.isEmpty else { return try status() }
        try await collect()
        if try load().enabled.contains(.drive) { try await push(to: drive, ignoringDelays: ignoringDelays) }
        return try status()
    }

    private func collect() async throws {
        guard try status().recoveryConfirmed else { return }
        try adoptStrays()
        for source in sources {
            var more = true
            var written = 0
            while more, written < lotsPerPass {
                more = false
                do {
                    let start = try cursor(of: source.id)
                    let batch = try await source.events(after: start.value, limit: Self.batchLimit)
                    var warning = start.warning
                    var incomplete: String?
                    if case .incomplete(let why) = batch.coverage {
                        incomplete = why
                        warning = "Couverture incomplète : \(why)"
                    }
                    if !batch.events.isEmpty {
                        try append(batch.events, cursor: batch.cursor ?? start.value, source: source.id, incomplete: incomplete)
                        written += 1
                    }
                    try update { $0.warnings[source.id] = warning }
                    more = batch.hasMore && !batch.events.isEmpty
                } catch {
                    // Lecture ou écriture impossible : aucun lot, donc aucun curseur avancé. La source reprendra ici.
                    let text = "Couverture incomplète : \(error.localizedDescription)"
                    try update { $0.warnings[source.id] = text }
                }
            }
        }
    }

    /// Curseur de la source : celui que porte son dernier lot. Si ce lot ne se relit plus (fichier disparu ou abîmé,
    /// clé absente), la source est relue depuis le début : des doublons sont possibles, aucune perte. Un trousseau
    /// verrouillé ou un fichier illisible pour le moment lève une erreur : on ne repart jamais du début à tort.
    private func cursor(of source: String) throws -> (value: String?, warning: String?) {
        guard let lot = try load().lots.last(where: { $0.source == source }) else { return (nil, nil) }
        let fallback = "Le dernier lot de la source « \(source) » ne se relit pas sur cet iPhone : la source est relue depuis le début. Des enregistrements peuvent être archivés deux fois, aucun n'est perdu."
        let url = lotsURL.appendingPathComponent(lot.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, fallback) }
        let data = try Data(contentsOf: url)
        // Le fichier doit être celui que nomme le manifeste : un autre lot mis à sa place ne déplace pas le curseur.
        guard ArchiveFormat.hex(ArchiveFormat.sha256(data)) == lot.sha256,
              let id = ArchiveFormat.data(hex: lot.keyID), let key = try keys.key(id: id),
              let plain = try? ArchiveFormat.open(data, key: key),
              let payload = try? ArchivePayload.decode(plain) else { return (nil, fallback) }
        return (payload.cursor, nil)
    }

    private func digest(_ lot: ArchiveLot) throws -> Data {
        guard let digest = ArchiveFormat.data(hex: lot.sha256), digest.count == 32 else {
            throw ArchiveError.storage("La file d'archivage porte une empreinte illisible : elle est conservée sans modification.")
        }
        return digest
    }

    /// Écrit un lot à la suite de l'archive. Aucune suspension entre la lecture de la file et son enregistrement :
    /// le rang et l'empreinte du précédent sont toujours ceux du dernier lot inscrit.
    private func append(_ events: [ArchiveEvent], cursor: String?, source: String, incomplete: String?) throws {
        var state = try load()
        guard let key = try keys.currentKey(), state.confirmedKeyID == ArchiveFormat.hex(ArchiveFormat.keyID(key)) else {
            throw ArchiveError.recoveryNotConfirmed
        }
        let sequence = (state.lots.last?.sequence ?? 0) + 1
        let previous = try state.lots.last.map(digest) ?? ArchiveFormat.firstDigest
        let payload = ArchivePayload(source: source, cursor: cursor, events: events, incomplete: incomplete)
        let plain = try ArchiveJSON.encoder.encode(payload)
        let sealed = try ArchiveFormat.seal(plain, key: key, batchID: .random(), sequence: sequence, previousDigest: previous,
                                            source: source, createdAt: now())
        let lot = ArchiveLot(header: try ArchiveFormat.header(of: sealed), sealed: sealed, payload: payload)
        try ArchiveFiles.makePrivateFolder(folder)
        try ArchiveFiles.makePrivateFolder(lotsURL)
        let url = lotsURL.appendingPathComponent(lot.fileName)
        try ArchiveFiles.writeDurably(sealed, to: url)
        // Relu depuis le disque avant d'être inscrit : un lot inscrit est un lot qui se relit.
        let written = try Data(contentsOf: url)
        guard written == sealed, try ArchiveFormat.open(written, key: key) == plain else {
            throw ArchiveError.verification("le lot relu diffère du lot écrit")
        }
        // Un arrêt ici laisse le lot sur le disque sans inscription : `adoptStrays` l'inscrira à la reprise.
        state.lots.append(lot)
        try ArchiveStateFile.save(state, to: stateURL)
    }

    /// Reprise après un arrêt brutal ou un état revenu en arrière : un lot présent sur le disque mais absent de la
    /// file est inscrit s'il prolonge exactement la suite (rang suivant, empreinte du dernier lot, clé connue,
    /// contenu authentique). Son curseur est dans son contenu : rien n'est archivé deux fois, rien n'est sauté.
    /// Tout autre fichier de lot inconnu est mis à part, jamais effacé.
    private func adoptStrays() throws {
        let old = try load()
        var state = old
        let known = Set(state.lots.map(\.fileName))
        var strays = ArchiveChain.lotFiles(in: lotsURL).filter { !known.contains($0.lastPathComponent) }
        guard !strays.isEmpty else { return }
        var progressed = true
        while progressed, !strays.isEmpty {
            progressed = false
            let sequence = (state.lots.last?.sequence ?? 0) + 1
            let previous = try state.lots.last.map(digest) ?? ArchiveFormat.firstDigest
            var heirs: [(index: Int, lot: ArchiveLot)] = []
            for (index, url) in strays.enumerated() {
                let data = try Data(contentsOf: url)
                guard let header = try? ArchiveFormat.header(of: data), header.sequence == sequence,
                      header.previousDigest == previous,
                      url.lastPathComponent == ArchiveLot.fileName(sequence: sequence, source: header.source, batchID: header.batchID),
                      let key = try keys.key(id: header.keyID),
                      let plain = try? ArchiveFormat.open(data, key: key),
                      let payload = try? ArchivePayload.decode(plain),
                      payload.source == header.source, !payload.events.isEmpty else { continue }
                heirs.append((index, ArchiveLot(header: header, sealed: data, payload: payload)))
            }
            guard heirs.count <= 1 else {
                throw ArchiveError.verification("deux lots présents prétendent au rang \(sequence), rien n'est modifié")
            }
            if let heir = heirs.first {
                state.lots.append(heir.lot)
                strays.remove(at: heir.index)
                progressed = true
            }
        }
        if state != old { try ArchiveStateFile.save(state, to: stateURL) }
        guard !strays.isEmpty else { return }
        let aside = folder.appendingPathComponent(Self.asideName, isDirectory: true)
        try ArchiveFiles.makePrivateFolder(aside)
        for url in strays {
            var target = aside.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) {
                target = aside.appendingPathComponent("\(url.lastPathComponent).\(UUID().uuidString)")
            }
            try FileManager.default.moveItem(at: url, to: target)
        }
    }

    private func set(_ batchID: String, _ destination: ArchiveDestinationID,
                     _ change: (inout ArchiveCopy) -> Void) throws {
        try update { state in
            guard let i = state.lots.firstIndex(where: { $0.batchID == batchID }) else { return }
            change(&state.lots[i][destination])
        }
    }

    /// Session d'envoi à retenir avant l'envoi des données : appelée par la destination, sur l'acteur.
    private func record(session: String, of batchID: String, _ destination: ArchiveDestinationID) throws {
        try set(batchID, destination) { $0.session = session }
    }

    private func push(to destination: ArchiveDestination, ignoringDelays: Bool) async throws {
        let id = destination.id
        var failure: String?
        for lot in try load().lots where lot[id].verifiedAt == nil {
            guard try load().enabled.contains(id) else { return }
            if !ignoringDelays, let next = lot[id].nextAttempt, next > now() {
                // Nouvel essai différé : l'erreur précédente reste affichée.
                if failure == nil {
                    failure = try load().lastError[id.rawValue] ?? "Un nouvel essai est prévu plus tard."
                }
                continue
            }
            do {
                let file = lotsURL.appendingPathComponent(lot.fileName)
                let local = try Data(contentsOf: file)
                guard local.count == lot.size, ArchiveFormat.hex(ArchiveFormat.sha256(local)) == lot.sha256 else {
                    throw ArchiveError.verification("le lot local de rang \(lot.sequence) est abîmé, il est conservé et n'est pas envoyé")
                }
                // Toujours consulter l'état réel avant d'envoyer : pas de doublon à la reprise.
                var remote = try await destination.find(name: lot.fileName)
                if let present = remote, present.sha256 != lot.sha256 || present.size != lot.size {
                    try await destination.quarantine(name: lot.fileName)
                    remote = nil
                }
                if remote == nil {
                    try set(lot.batchID, id) { $0.startedAt = self.now() }
                    let batchID = lot.batchID
                    try await destination.upload(file: file, name: lot.fileName, resume: lot[id].session) { session in
                        try await self.record(session: session, of: batchID, id)
                    }
                    remote = try await destination.find(name: lot.fileName)
                }
                guard let remote, remote.size == lot.size, remote.sha256 == lot.sha256 else {
                    if remote != nil { try await destination.quarantine(name: lot.fileName) }
                    try set(lot.batchID, id) { $0.session = nil; $0.startedAt = nil }
                    throw ArchiveError.verification("la copie distante diffère du lot, elle est mise en quarantaine")
                }
                try set(lot.batchID, id) {
                    $0.verifiedAt = self.now()
                    $0.remoteIdentifier = remote.identifier
                    $0.startedAt = nil
                    $0.session = nil
                    $0.nextAttempt = nil
                }
                try update { $0.lastSuccess[id.rawValue] = self.now() }
            } catch {
                failure = error.localizedDescription
                let attempts = lot[id].attempts + 1
                // Délai progressif : 1, 2, 4 minutes et ainsi de suite, 6 heures au plus.
                let delay = min(60 * pow(2, Double(min(attempts - 1, 12))), 6 * 3600)
                // Seule une coupure de connexion laisse un envoi « en cours », à reprendre avec sa session.
                var interrupted = false
                if case ArchiveError.unreachable = error { interrupted = true }
                try set(lot.batchID, id) {
                    $0.attempts = attempts
                    $0.nextAttempt = self.now().addingTimeInterval(delay)
                    if !interrupted { $0.startedAt = nil }
                }
                // Destination injoignable ou absente : inutile d'essayer les lots suivants.
                if interrupted { break }
                if case ArchiveError.notConfigured = error { break }
            }
        }
        let message = failure
        try update { $0.lastError[id.rawValue] = message }
    }

    /// Reçus déposés par l'outil du Mac : un lot passe à « copie Mac vérifiée » seulement si le reçu porte la même
    /// taille et la même empreinte que le lot.
    private func applyMacReceipts() throws {
        let url = folder.appendingPathComponent(MacCopier.receiptsName)
        guard let data = try? Data(contentsOf: url),
              let file = try? ArchiveJSON.decoder.decode(MacReceipts.self, from: data) else { return }
        try update { state in
            for receipt in file.receipts {
                guard let i = state.lots.firstIndex(where: { $0.batchID == receipt.batchID }),
                      state.lots[i].mac.verifiedAt == nil,
                      state.lots[i].size == receipt.size, state.lots[i].sha256 == receipt.sha256 else { continue }
                state.lots[i].mac.verifiedAt = receipt.verifiedAt
                let previous = state.lastSuccess[ArchiveDestinationID.mac.rawValue] ?? .distantPast
                state.lastSuccess[ArchiveDestinationID.mac.rawValue] = max(previous, receipt.verifiedAt)
            }
        }
    }

    // MARK: Contrôle et relecture

    /// Contrôle du cache local : intégrité de chaque lot, ordre, absence de trou, conformité au manifeste.
    public func verify() throws -> ArchiveChainReport {
        ArchiveChain.verify(folder: lotsURL, keys: keys, expected: try load().lots)
    }

    /// Bouton « Restaurer un échantillon » : contrôle toute la suite puis relit le lot le plus récent avec la clé du
    /// trousseau, en mémoire seulement. Aucun fichier clair n'est créé, rien n'est réinjecté dans l'application.
    public func restoreSample() throws -> ArchiveSample {
        let state = try load()
        guard let lot = state.lots.last else { throw ArchiveError.storage("Aucun lot à relire pour le moment.") }
        let report = ArchiveChain.verify(folder: lotsURL, keys: keys, expected: state.lots)
        if let problem = report.problems.first { throw ArchiveError.verification(problem) }
        let data = try Data(contentsOf: lotsURL.appendingPathComponent(lot.fileName))
        guard let key = try keys.key(id: ArchiveFormat.header(of: data).keyID) else { throw ArchiveError.missingKey }
        let payload = try ArchivePayload.decode(ArchiveFormat.open(data, key: key))
        return ArchiveSample(eventCount: payload.events.count, periodStart: lot.periodStart, periodEnd: lot.periodEnd,
                             lots: report.lots, authenticated: report.authenticated)
    }
}
