import CryptoKit
import Foundation
import Security

/// Clés d'archive. Une clé n'est jamais supprimée : la rotation en ajoute une et la désigne comme courante,
/// les anciennes restent lisibles pour les lots qu'elles ont chiffrés.
public protocol ArchiveKeyStore: Sendable {
    /// Nil seulement si aucune clé n'existe. Un trousseau verrouillé ou illisible lève une erreur.
    func currentKey() throws -> SymmetricKey?
    /// Nil seulement si cette clé n'existe pas. Un trousseau verrouillé ou illisible lève une erreur.
    func key(id: Data) throws -> SymmetricKey?
    func allKeys() throws -> [SymmetricKey]
    /// Ajoute la clé (sans écraser les autres) et la désigne comme courante.
    func add(_ key: SymmetricKey) throws
}

public extension ArchiveKeyStore {
    /// Nouvelle clé aléatoire de 256 bits, tirée par CryptoKit.
    @discardableResult
    func createKey() throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        try add(key)
        return key
    }
}

/// Code de récupération hors ligne : « GPK1 » puis 16 groupes de 4 caractères en base32 (RFC 4648).
/// Les 40 octets codés sont : 4 premiers octets de l'identifiant de clé, clé (32), contrôle (4 premiers octets
/// du SHA-256 des 36 précédents), qui détecte une erreur de saisie. Ce code EST la clé : il ne s'écrit que sur
/// papier ou dans un coffre hors ligne.
public enum RecoveryCode {
    static let prefix = "GPK1"
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func encode(_ key: SymmetricKey) -> String {
        var payload = Data(ArchiveFormat.keyID(key).prefix(4))
        key.withUnsafeBytes { payload.append(contentsOf: $0) }
        payload += Data(SHA256.hash(data: payload).prefix(4))
        var buffer = 0, bits = 0
        var characters: [Character] = []
        for byte in payload {
            buffer = (buffer << 8 | Int(byte)) & 0xFFF
            bits += 8
            while bits >= 5 {
                bits -= 5
                characters.append(alphabet[buffer >> bits & 31])
            }
        }
        let groups = stride(from: 0, to: characters.count, by: 4).map { String(characters[$0..<min($0 + 4, characters.count)]) }
        return ([prefix] + groups).joined(separator: " ")
    }

    public static func decode(_ text: String) throws -> SymmetricKey {
        var clean = text.uppercased().filter { !$0.isWhitespace }
        let invalid = ArchiveError.malformed("code de récupération incorrect, vérifie la saisie")
        guard clean.hasPrefix(prefix) else { throw invalid }
        clean.removeFirst(prefix.count)
        guard clean.count == 64 else { throw invalid }
        var buffer = 0, bits = 0
        var payload = Data()
        for character in clean {
            guard let value = alphabet.firstIndex(of: character) else { throw invalid }
            buffer = (buffer << 5 | value) & 0xFFF
            bits += 5
            if bits >= 8 {
                bits -= 8
                payload.append(UInt8(buffer >> bits & 0xFF))
            }
        }
        guard payload.count == 40, Data(SHA256.hash(data: payload.prefix(36)).prefix(4)) == payload.suffix(4) else { throw invalid }
        let key = SymmetricKey(data: payload.subdata(in: 4..<36))
        guard ArchiveFormat.keyID(key).prefix(4) == payload.prefix(4) else { throw invalid }
        return key
    }
}

/// Accès au trousseau, séparé du rangement des clés : la logique du magasin se vérifie ainsi avec un faux trousseau,
/// sans écrire dans celui du Mac qui compile.
protocol KeychainBackend: Sendable {
    /// Nil seulement si l'élément n'existe pas : un trousseau verrouillé est une erreur, pas une absence.
    func read(service: String, account: String) throws -> Data?
    /// Crée l'élément ou remplace sa valeur. Ne supprime jamais rien.
    func write(_ data: Data, service: String, account: String) throws
    /// Noms des éléments du service. Vide seulement s'il n'y en a aucun.
    func accounts(service: String) throws -> [String]
}

/// Trousseau du système (iOS, macOS), par les seules fonctions du cadre Security.
struct SystemKeychain: KeychainBackend {
    private static func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Élément tel qu'il est demandé au trousseau : lisible après le premier déverrouillage, sur cet appareil
    /// seulement, jamais synchronisé, sans groupe partagé.
    static func item(_ data: Data, service: String, account: String) -> [String: Any] {
        var item = query(service: service, account: account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrSynchronizable as String] = false
        return item
    }

    func read(service: String, account: String) throws -> Data? {
        var request = Self.query(service: service, account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ArchiveError.storage("Trousseau illisible pour le moment (code \(status)).")
        }
        return data
    }

    func write(_ data: Data, service: String, account: String) throws {
        var status = SecItemAdd(Self.item(data, service: service, account: account) as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(Self.query(service: service, account: account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ArchiveError.storage("Écriture dans le trousseau impossible (code \(status)).") }
    }

    func accounts(service: String) throws -> [String] {
        let request: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                      kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let list = result as? [[String: Any]] else {
            throw ArchiveError.storage("Trousseau illisible pour le moment (code \(status)).")
        }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

/// Clés rangées dans le trousseau : une entrée par clé, nommée par son identifiant, et une entrée « courante » qui
/// désigne la clé en service. Les éléments ne quittent pas cet appareil (`ThisDeviceOnly`, jamais synchronisés) et
/// l'export complet de Gluciprote les écarte : la seule copie hors de l'iPhone est le code de récupération.
/// La clé n'est pas dans le Secure Enclave : une clé AES ne peut pas y être placée.
public struct KeychainKeyStore: ArchiveKeyStore {
    public static let service = "fr.webup.glucoprot.archive"
    private static let current = "courante"

    private let service: String
    private let backend: KeychainBackend

    public init(service: String = KeychainKeyStore.service) {
        self.init(service: service, backend: SystemKeychain())
    }

    init(service: String, backend: KeychainBackend) {
        self.service = service
        self.backend = backend
    }

    public func currentKey() throws -> SymmetricKey? {
        guard let id = try backend.read(service: service, account: Self.current) else { return nil }
        // La désignation existe : la clé doit exister aussi. Son absence n'est jamais prise pour « aucune clé »,
        // sinon une clé neuve remplacerait en silence celle des lots déjà écrits.
        guard let key = try key(id: id) else {
            throw ArchiveError.storage("La clé d'archive désignée par le trousseau est introuvable.")
        }
        return key
    }

    public func key(id: Data) throws -> SymmetricKey? {
        guard let data = try backend.read(service: service, account: ArchiveFormat.hex(id)) else { return nil }
        let key = SymmetricKey(data: data)
        // Un élément qui ne correspond pas à son nom n'est pas une clé de ce module.
        guard key.bitCount == 256, ArchiveFormat.keyID(key) == id else {
            throw ArchiveError.storage("Une clé du trousseau ne correspond pas à son identifiant.")
        }
        return key
    }

    public func allKeys() throws -> [SymmetricKey] {
        // Seules les entrées nommées comme un identifiant de clé (16 octets en hexadécimal) sont des clés.
        try backend.accounts(service: service).sorted().compactMap { account in
            guard let id = ArchiveFormat.data(hex: account), id.count == 16 else { return nil }
            return try key(id: id)
        }
    }

    /// La clé est écrite avant d'être désignée comme courante : un arrêt entre les deux ne perd rien.
    public func add(_ key: SymmetricKey) throws {
        guard key.bitCount == 256 else { throw ArchiveError.malformed("la clé doit faire 256 bits") }
        let id = ArchiveFormat.keyID(key)
        try backend.write(key.withUnsafeBytes { Data($0) }, service: service, account: ArchiveFormat.hex(id))
        try backend.write(id, service: service, account: Self.current)
    }
}

/// Clés en mémoire : essais, banc et outil Mac.
public final class MemoryKeyStore: ArchiveKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [SymmetricKey] = []
    private var current: SymmetricKey?

    public init() {}
    public func currentKey() throws -> SymmetricKey? { lock.withLock { current } }
    public func key(id: Data) throws -> SymmetricKey? { lock.withLock { keys.first { ArchiveFormat.keyID($0) == id } } }
    public func allKeys() throws -> [SymmetricKey] { lock.withLock { keys } }
    public func add(_ key: SymmetricKey) throws {
        lock.withLock {
            if !keys.contains(key) { keys.append(key) }
            current = key
        }
    }
}
