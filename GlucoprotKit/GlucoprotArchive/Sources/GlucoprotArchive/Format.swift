import Compression
import CryptoKit
import Foundation

public enum ArchiveError: Error, Equatable, LocalizedError {
    case malformed(String)
    case unknownVersion(Int)
    case authentication
    case wrongKey
    case missingKey
    case notConfigured(String)
    case unreachable(String)
    case verification(String)
    case recoveryNotConfirmed
    case notTested
    case busy
    case storage(String)

    private static func sentence(_ text: String) -> String { text.hasSuffix(".") ? text : text + "." }

    public var errorDescription: String? {
        switch self {
        case .malformed(let why): return "Lot illisible : \(Self.sentence(why))"
        case .unknownVersion(let v): return "Version de format inconnue (\(v)). Une version plus récente du lecteur est nécessaire."
        case .authentication: return "Le lot ne passe pas le contrôle d'authenticité : la clé est fausse ou le fichier a été modifié."
        case .wrongKey: return "Cette clé n'est pas celle de ce lot."
        case .missingKey: return "La clé de ce lot n'est pas dans le trousseau. Utilise le code de récupération avec le lecteur du Mac."
        case .notConfigured(let what): return what
        case .unreachable(let why): return why
        case .verification(let why): return "Contrôle refusé : \(Self.sentence(why))"
        case .recoveryNotConfirmed: return "Affiche puis confirme d'abord le code de récupération."
        case .notTested: return "Lance d'abord le test de cette destination : elle ne s'active qu'après un test réussi."
        case .busy: return "Une synchronisation est déjà en cours."
        case .storage(let why): return why
        }
    }
}

/// Identifiant stable d'un lot (16 octets tirés au hasard à l'écriture du lot). Le fichier n'est écrit qu'une fois :
/// une reprise renvoie le même fichier sous le même nom, jamais un doublon.
public struct ArchiveBatchID: Hashable, Sendable {
    public let bytes: Data
    public init(_ bytes: Data) { self.bytes = bytes }
    public var hex: String { ArchiveFormat.hex(bytes) }

    public static func random() -> ArchiveBatchID {
        ArchiveBatchID(withUnsafeBytes(of: UUID().uuid) { Data($0) })
    }
}

public struct ArchiveHeader: Equatable, Sendable {
    public var version: Int
    public var keyID: Data
    public var batchID: ArchiveBatchID
    /// Rang du lot dans l'archive : 1, 2, 3 et ainsi de suite, sans trou.
    public var sequence: Int
    /// SHA-256 du fichier du lot précédent (32 octets nuls pour le premier lot).
    public var previousDigest: Data
    public var createdAt: Date
    public var plaintextLength: Int
    public var ciphertextLength: Int
    public var source: String
    public var nonce: Data
    /// Longueur de l'en-tête, nonce compris : ce sont les données associées authentifiées.
    public var length: Int
}

/// Format d'un lot, version 1. Entiers en gros-boutiste.
///
/// | Position | Taille | Contenu |
/// |---|---|---|
/// | 0 | 4 | « GPAR » |
/// | 4 | 1 | version (1) |
/// | 5 | 1 | compression (1 : deflate brut, RFC 1951, sans en-tête zlib) |
/// | 6 | 2 | réservé (0) |
/// | 8 | 16 | identifiant de clé |
/// | 24 | 16 | identifiant du lot |
/// | 40 | 8 | rang du lot dans l'archive (1 pour le premier) |
/// | 48 | 32 | SHA-256 du fichier du lot précédent (zéros pour le premier) |
/// | 80 | 8 | date de création, millisecondes depuis 1970 |
/// | 88 | 8 | longueur du clair avant compression |
/// | 96 | 8 | longueur du texte chiffré |
/// | 104 | 1 | longueur n du nom de source (1 à 32) |
/// | 105 | n | nom de source (minuscules, chiffres et points) |
/// | 105+n | 12 | nonce AES-GCM |
/// | 117+n | longueur chiffrée | texte chiffré (AES-256-GCM du clair compressé) |
/// | fin | 16 | étiquette AES-GCM |
///
/// Les données associées sont tous les octets qui précèdent le texte chiffré : l'en-tête entier est authentifié.
/// Le rang et l'empreinte du précédent relient les lots entre eux : un lot retiré, remplacé ou déplacé se voit.
public enum ArchiveFormat {
    static let magic = Data("GPAR".utf8)
    public static let version = 1
    static let deflate: UInt8 = 1
    static let fixedLength = 105
    static let nonceLength = 12
    static let tagLength = 16
    static let digestLength = 32
    static let maximumSequence = UInt64(1) << 53
    static let maximumMilliseconds = UInt64(1) << 53
    public static let maximumPlaintext = 64 * 1024 * 1024
    /// Empreinte « précédente » du premier lot.
    public static let firstDigest = Data(count: 32)

    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// Nil si le texte n'est pas une suite de paires hexadécimales en minuscules.
    public static func data(hex text: String) -> Data? {
        let digits = Array(text.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var data = Data(capacity: digits.count / 2)
        func value(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            default: return nil
            }
        }
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let high = value(digits[i]), let low = value(digits[i + 1]) else { return nil }
            data.append(high << 4 | low)
        }
        return data
    }

    public static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// 16 premiers octets de SHA-256(« GPAR key id » puis la clé) : désigne la clé sans la révéler.
    public static func keyID(_ key: SymmetricKey) -> Data {
        var hash = SHA256()
        hash.update(data: Data("GPAR key id".utf8))
        key.withUnsafeBytes { hash.update(bufferPointer: $0) }
        return Data(hash.finalize().prefix(16))
    }

    /// Nom de source : 1 à 32 caractères parmi les minuscules, les chiffres et le point. Il est écrit en clair
    /// dans l'en-tête et dans le nom du fichier : aucune valeur de santé, aucun séparateur de chemin.
    public static func isValidSource(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        return (1...32).contains(bytes.count) && bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 46 }
    }

    public static func seal(_ plaintext: Data, key: SymmetricKey, batchID: ArchiveBatchID, sequence: Int,
                            previousDigest: Data, source: String, createdAt: Date) throws -> Data {
        guard key.bitCount == 256 else { throw ArchiveError.malformed("la clé doit faire 256 bits") }
        guard !plaintext.isEmpty, plaintext.count <= maximumPlaintext else { throw ArchiveError.malformed("taille du contenu") }
        guard batchID.bytes.count == 16 else { throw ArchiveError.malformed("identifiant de lot") }
        guard isValidSource(source) else { throw ArchiveError.malformed("nom de source") }
        guard sequence >= 1, UInt64(sequence) <= maximumSequence, previousDigest.count == digestLength,
              (sequence == 1) == (previousDigest == firstDigest) else { throw ArchiveError.malformed("rang ou empreinte du lot précédent") }
        let milliseconds = (createdAt.timeIntervalSince1970 * 1000).rounded()
        guard milliseconds.isFinite, milliseconds >= 0, milliseconds <= Double(maximumMilliseconds) else {
            throw ArchiveError.malformed("date de création")
        }
        let compressed = try (plaintext as NSData).compressed(using: .zlib) as Data
        // Nonce de 12 octets tiré au hasard par CryptoKit à chaque écriture : jamais réutilisé avec la même clé.
        let nonce = AES.GCM.Nonce()
        var header = magic
        header.append(contentsOf: [UInt8(version), deflate, 0, 0])
        header += keyID(key)
        header += batchID.bytes
        header += bytes(UInt64(sequence))
        header += previousDigest
        header += bytes(UInt64(milliseconds))
        header += bytes(UInt64(plaintext.count))
        header += bytes(UInt64(compressed.count))
        header.append(UInt8(source.utf8.count))
        header += Data(source.utf8)
        header += Data(nonce)
        let box = try AES.GCM.seal(compressed, using: key, nonce: nonce, authenticating: header)
        return header + box.ciphertext + box.tag
    }

    /// Lit l'en-tête sans clé. Il n'est prouvé authentique qu'après `open`.
    public static func header(of sealed: Data) throws -> ArchiveHeader {
        let data = Data(sealed) // indices à partir de zéro
        guard data.count >= 5, data.prefix(4) == magic else { throw ArchiveError.malformed("ce n'est pas un lot Gluciprote") }
        guard data[4] == UInt8(version) else { throw ArchiveError.unknownVersion(Int(data[4])) }
        guard data.count >= fixedLength + 1 + nonceLength + tagLength else { throw ArchiveError.malformed("le fichier est tronqué") }
        guard data[5] == deflate, data[6] == 0, data[7] == 0 else { throw ArchiveError.malformed("compression ou champ réservé inconnu") }
        let sequence = integer(data, 40), created = integer(data, 80), plain = integer(data, 88), cipher = integer(data, 96)
        let previous = data.subdata(in: 48..<80)
        let nameLength = Int(data[104])
        let length = fixedLength + nameLength + nonceLength
        guard sequence >= 1, sequence <= maximumSequence, (sequence == 1) == (previous == firstDigest) else {
            throw ArchiveError.malformed("rang ou empreinte du lot précédent")
        }
        guard created <= maximumMilliseconds else { throw ArchiveError.malformed("date de création") }
        guard (1...32).contains(nameLength), plain > 0, plain <= UInt64(maximumPlaintext),
              cipher > 0, cipher <= UInt64(maximumPlaintext) + 65_536,
              data.count == length + Int(cipher) + tagLength else {
            throw ArchiveError.malformed("longueur incohérente, le fichier est tronqué ou modifié")
        }
        guard let source = String(data: data.subdata(in: fixedLength..<fixedLength + nameLength), encoding: .utf8),
              isValidSource(source) else { throw ArchiveError.malformed("nom de source") }
        return ArchiveHeader(version: version, keyID: data.subdata(in: 8..<24), batchID: ArchiveBatchID(data.subdata(in: 24..<40)),
                             sequence: Int(sequence), previousDigest: previous,
                             createdAt: Date(timeIntervalSince1970: Double(created) / 1000),
                             plaintextLength: Int(plain), ciphertextLength: Int(cipher), source: source,
                             nonce: data.subdata(in: length - nonceLength..<length), length: length)
    }

    /// Authentifie puis déchiffre et décompresse. Rien n'est rendu si un seul octet du lot a changé.
    public static func open(_ sealed: Data, key: SymmetricKey) throws -> Data {
        guard key.bitCount == 256 else { throw ArchiveError.malformed("la clé doit faire 256 bits") }
        let data = Data(sealed)
        let header = try header(of: data)
        guard header.keyID == keyID(key) else { throw ArchiveError.wrongKey }
        let compressed: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: header.nonce),
                                            ciphertext: data.subdata(in: header.length..<data.count - tagLength),
                                            tag: data.suffix(tagLength))
            compressed = try AES.GCM.open(box, using: key, authenticating: data.prefix(header.length))
        } catch {
            throw ArchiveError.authentication
        }
        return try inflate(compressed, expected: header.plaintextLength)
    }

    /// Décompression bornée à la longueur annoncée : un octet de plus suffit à voir un dépassement.
    private static func inflate(_ compressed: Data, expected: Int) throws -> Data {
        guard !compressed.isEmpty, expected > 0 else { throw ArchiveError.malformed("longueur après décompression") }
        var output = Data(count: expected + 1)
        let written: Int = output.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, expected + 1, from, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { throw ArchiveError.malformed("longueur après décompression") }
        output.removeLast()
        return output
    }

    private static func bytes(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private static func integer(_ data: Data, _ offset: Int) -> UInt64 {
        data.subdata(in: offset..<offset + 8).reduce(0) { $0 << 8 | UInt64($1) }
    }
}
