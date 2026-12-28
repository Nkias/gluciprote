import Foundation

public enum ArchiveDestinationID: String, Codable, CaseIterable, Sendable {
    case drive, mac
}

public struct RemoteLot: Sendable {
    public var identifier: String
    public var size: Int
    public var sha256: String

    public init(identifier: String, size: Int, sha256: String) {
        self.identifier = identifier
        self.size = size
        self.sha256 = sha256
    }
}

/// Destination d'archive. Aucune opération de partage ni de suppression : une copie douteuse est mise en quarantaine.
public protocol ArchiveDestination: Sendable {
    var id: ArchiveDestinationID { get }
    func test() async throws
    /// Taille et empreinte SHA-256 (hexadécimal) du fichier réellement présent, nil s'il est absent.
    func find(name: String) async throws -> RemoteLot?
    /// `resume` : session d'un envoi interrompu ; `checkpoint` enregistre la session avant l'envoi des données.
    func upload(file: URL, name: String, resume: String?, checkpoint: @Sendable (String) async throws -> Void) async throws
    func download(name: String) async throws -> Data
    func quarantine(name: String) async throws
}

/// Drive privé (portée `drive.file`, jamais de lien de partage). L'authentification Google n'est pas écrite :
/// chaque opération le dit clairement, la destination ne peut pas être activée et aucun octet ne part sur le réseau.
public struct GoogleDriveDestination: ArchiveDestination {
    public let id = ArchiveDestinationID.drive
    public static let message = "Google Drive : non configuré. La connexion au compte Google n'existe pas encore dans cette version."

    public init() {}
    public func test() async throws { throw ArchiveError.notConfigured(Self.message) }
    public func find(name: String) async throws -> RemoteLot? { throw ArchiveError.notConfigured(Self.message) }
    public func upload(file: URL, name: String, resume: String?, checkpoint: @Sendable (String) async throws -> Void) async throws {
        throw ArchiveError.notConfigured(Self.message)
    }
    public func download(name: String) async throws -> Data { throw ArchiveError.notConfigured(Self.message) }
    public func quarantine(name: String) async throws { throw ArchiveError.notConfigured(Self.message) }
}

/// Dossier local privé (0700, fichiers 0600) : copie Mac et essais.
public struct FolderDestination: ArchiveDestination {
    public let id = ArchiveDestinationID.mac
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    private func prepare() throws {
        try ArchiveFiles.makePrivateFolder(folder)
    }

    /// Le nom ne désigne jamais un autre dossier.
    private func url(_ name: String) throws -> URL {
        guard ArchiveLot.isValidFileName(name) else { throw ArchiveError.malformed("nom de fichier refusé") }
        return folder.appendingPathComponent(name)
    }

    public func test() async throws { try prepare() }

    public func find(name: String) async throws -> RemoteLot? {
        let url = try url(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return RemoteLot(identifier: url.path, size: data.count, sha256: ArchiveFormat.hex(ArchiveFormat.sha256(data)))
    }

    public func upload(file: URL, name: String, resume: String?, checkpoint: @Sendable (String) async throws -> Void) async throws {
        try prepare()
        try ArchiveFiles.writeDurably(try Data(contentsOf: file), to: try url(name))
    }

    public func download(name: String) async throws -> Data { try Data(contentsOf: try url(name)) }

    public func quarantine(name: String) async throws {
        try ArchiveFiles.setAside(try url(name), suffix: "quarantaine")
    }
}

enum ArchiveFiles {
    static func makePrivateFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Écriture complète ou rien : fichier temporaire synchronisé sur le disque, puis renommage atomique.
    static func writeDurably(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partiel")
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: attributes) else {
            throw ArchiveError.storage("Écriture impossible dans le dossier d'archive.")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: data)
            // Vidage jusqu'au support quand le système le permet, sinon vidage ordinaire.
            if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
            guard rename(temporary.path, url.path) == 0 else {
                throw ArchiveError.storage("Renommage impossible dans le dossier d'archive.")
            }
        } catch {
            // Seul le fichier temporaire de ce module est retiré : aucune donnée n'est jamais effacée.
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Met un fichier à part sous un autre nom, dans le même dossier : rien n'est jamais effacé.
    static func setAside(_ url: URL, suffix: String) throws {
        let target = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).\(suffix)-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: url, to: target)
    }
}
