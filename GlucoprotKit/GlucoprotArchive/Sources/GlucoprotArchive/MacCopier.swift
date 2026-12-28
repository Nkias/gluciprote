import Foundation

public struct MacReceipts: Codable, Sendable {
    public struct Receipt: Codable, Sendable {
        public var batchID: String
        public var sequence: Int
        public var fileName: String
        public var size: Int
        public var sha256: String
        public var verifiedAt: Date

        public init(batchID: String, sequence: Int, fileName: String, size: Int, sha256: String, verifiedAt: Date) {
            self.batchID = batchID
            self.sequence = sequence
            self.fileName = fileName
            self.size = size
            self.sha256 = sha256
            self.verifiedAt = verifiedAt
        }
    }

    public var version = 1
    public var receipts: [Receipt]

    public init(receipts: [Receipt]) { self.receipts = receipts }
}

/// Côté Mac : vérifie les lots tirés de l'iPhone (taille, empreinte, en-tête, sans clé), les copie dans le dossier
/// privé, contrôle la copie entière (ordre, absence de trou, empreintes, manifeste) puis écrit un reçu par lot.
/// L'iPhone applique les reçus : « copie Mac vérifiée ». Un lot ne reçoit un reçu que si tous les lots qui le
/// précèdent sont eux aussi sur le Mac, intacts. Rien n'est jamais effacé : une copie douteuse est mise à part.
public enum MacCopier {
    public static let receiptsName = "recus-mac.json"

    public struct Report: Sendable {
        /// Lots qui ont un reçu à la fin de ce passage.
        public var verified = 0
        /// Lots copiés pendant ce passage.
        public var copied = 0
        public var failures: [String] = []
    }

    /// Un dossier synchronisé avec un service en ligne ne compte pas comme copie Mac indépendante.
    public static func checkPrivate(_ url: URL) throws {
        let path = url.resolvingSymlinksInPath().path
        for marker in ["/Library/CloudStorage/", "/Library/Mobile Documents/", "/Google Drive", "/GoogleDrive", "/Dropbox", "/OneDrive"]
        where path.contains(marker) {
            throw ArchiveError.storage("Ce dossier est synchronisé avec un service en ligne : choisis un dossier privé local.")
        }
    }

    /// Reçus déjà écrits dans un dossier du Mac. Nil s'il n'y en a pas ; un fichier illisible est une erreur,
    /// jamais « aucun reçu ».
    public static func storedReceipts(in folder: URL) throws -> MacReceipts? {
        let url = folder.appendingPathComponent(receiptsName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let file = try? ArchiveJSON.decoder.decode(MacReceipts.self, from: Data(contentsOf: url)), file.version == 1 else {
            throw ArchiveError.storage("Le fichier des reçus du Mac est illisible : il est conservé sans modification.")
        }
        return file
    }

    @discardableResult
    public static func run(from pulled: URL, to target: URL, now: Date = Date()) async throws -> Report {
        try checkPrivate(target)
        let stateURL = pulled.appendingPathComponent(ArchiveStateFile.name)
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            throw ArchiveError.storage("Aucune file d'archivage (etat.json) dans le dossier tiré.")
        }
        let state = try ArchiveStateFile.load(stateURL)
        let destination = FolderDestination(folder: target)
        try await destination.test()

        // Les reçus précédents sont conservés ; un fichier illisible arrête tout plutôt que d'être écrasé.
        let receiptsURL = target.appendingPathComponent(receiptsName)
        var receipts: [String: MacReceipts.Receipt] = [:]
        for receipt in try storedReceipts(in: target)?.receipts ?? [] { receipts[receipt.batchID] = receipt }

        var report = Report()
        for lot in state.lots {
            do {
                // Le nom vient d'un fichier tiré : il ne doit désigner aucun autre dossier.
                guard ArchiveLot.isValidFileName(lot.fileName) else { throw ArchiveError.malformed("nom de fichier refusé") }
                let copy = target.appendingPathComponent(lot.fileName)
                let copyExists = FileManager.default.fileExists(atPath: copy.path)
                if copyExists {
                    guard !ArchiveFiles.isDataless(copy) else {
                        throw ArchiveError.verification("la copie du Mac est un fichier « à la demande », absent du disque")
                    }
                    if let present = try await destination.find(name: lot.fileName),
                       present.sha256 == lot.sha256, present.size == lot.size { continue }
                }
                let file = pulled.appendingPathComponent(ArchiveEngine.lotsName).appendingPathComponent(lot.fileName)
                guard FileManager.default.fileExists(atPath: file.path) else {
                    throw ArchiveError.verification("le lot est absent du dossier tiré")
                }
                guard !ArchiveFiles.isDataless(file) else {
                    throw ArchiveError.verification("le lot tiré est un fichier « à la demande », absent du disque")
                }
                let data = try Data(contentsOf: file)
                guard data.count == lot.size, ArchiveFormat.hex(ArchiveFormat.sha256(data)) == lot.sha256 else {
                    throw ArchiveError.verification("taille ou empreinte différente du manifeste")
                }
                let header = try ArchiveFormat.header(of: data)
                guard header.batchID.hex == lot.batchID, header.sequence == lot.sequence, header.source == lot.source else {
                    throw ArchiveError.verification("en-tête différent du manifeste")
                }
                if copyExists { try await destination.quarantine(name: lot.fileName) }
                try await destination.upload(file: file, name: lot.fileName, resume: nil, checkpoint: { _ in })
                report.copied += 1
            } catch {
                report.failures.append("Lot de rang \(lot.sequence) : \(error.localizedDescription)")
            }
        }

        // Contrôle de la copie du Mac tout entière, relue depuis le disque.
        let chain = ArchiveChain.verify(folder: target, keys: nil, expected: state.lots)
        report.failures += chain.problems
        for lot in state.lots where lot.sequence <= chain.intactThrough {
            if receipts[lot.batchID]?.sha256 != lot.sha256 {
                receipts[lot.batchID] = MacReceipts.Receipt(batchID: lot.batchID, sequence: lot.sequence, fileName: lot.fileName,
                                                           size: lot.size, sha256: lot.sha256, verifiedAt: now)
            }
            report.verified += 1
        }
        let file = MacReceipts(receipts: receipts.values.sorted { ($0.sequence, $0.batchID) < ($1.sequence, $1.batchID) })
        try ArchiveFiles.writeDurably(try ArchiveJSON.encoder.encode(file), to: receiptsURL)
        return report
    }
}
