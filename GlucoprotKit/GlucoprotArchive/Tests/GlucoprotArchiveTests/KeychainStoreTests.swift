import CryptoKit
import Security
import XCTest
@testable import GlucoprotArchive

/// Trousseau fictif en mémoire. Il remplace les appels au trousseau d'iOS, qui n'existe pas hors d'une application :
/// ces essais portent sur la logique du magasin de clés, pas sur le trousseau lui-même.
private final class FauxTrousseau: KeychainBackend, @unchecked Sendable {
    var items: [String: Data] = [:]
    var locked = false
    /// Écritures encore permises avant un échec (nil : sans limite).
    var writesLeft: Int?
    var writes = 0

    private func check() throws {
        if locked { throw ArchiveError.storage("Trousseau illisible pour le moment (code -25308).") }
    }

    func read(service: String, account: String) throws -> Data? {
        try check()
        return items["\(service)|\(account)"]
    }

    func write(_ data: Data, service: String, account: String) throws {
        try check()
        if let left = writesLeft {
            guard left > 0 else { throw ArchiveError.storage("Écriture dans le trousseau impossible (code -1).") }
            writesLeft = left - 1
        }
        writes += 1
        items["\(service)|\(account)"] = data
    }

    func accounts(service: String) throws -> [String] {
        try check()
        return items.keys.filter { $0.hasPrefix(service + "|") }.map { String($0.dropFirst(service.count + 1)) }
    }
}

final class KeychainStoreTests: ArchiveTestCase {
    private let trousseau = FauxTrousseau()
    private let service = "essai.archive"
    private var store: KeychainKeyStore { KeychainKeyStore(service: service, backend: trousseau) }

    func testEmptyKeychainHasNoKey() throws {
        XCTAssertNil(try store.currentKey())
        XCTAssertEqual(try store.allKeys(), [])
        XCTAssertNil(try store.key(id: ArchiveFormat.keyID(Fixe.cle)))
        XCTAssertEqual(trousseau.writes, 0)
    }

    func testRotationKeepsEveryKeyAndNamesTheCurrentOne() throws {
        let first = try store.createKey()
        XCTAssertEqual(try store.currentKey(), first)
        let second = try store.createKey()
        XCTAssertEqual(first.bitCount, 256)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try store.currentKey(), second)
        XCTAssertEqual(try store.key(id: ArchiveFormat.keyID(first)), first, "l'ancienne clé reste lisible")
        XCTAssertEqual(Set(try store.allKeys().map(ArchiveFormat.keyID)), [ArchiveFormat.keyID(first), ArchiveFormat.keyID(second)])
        // Rangement : une entrée par clé, nommée par son identifiant, et une entrée qui désigne la clé courante.
        XCTAssertEqual(Set(try trousseau.accounts(service: service)),
                       ["courante", ArchiveFormat.hex(ArchiveFormat.keyID(first)), ArchiveFormat.hex(ArchiveFormat.keyID(second))])
        XCTAssertEqual(trousseau.items["\(service)|courante"], ArchiveFormat.keyID(second))
        // Ajouter une clé déjà connue ne crée pas de doublon et la désigne de nouveau.
        try store.add(first)
        XCTAssertEqual(try store.currentKey(), first)
        XCTAssertEqual(try store.allKeys().count, 2)
        // Un autre service ne voit rien de celui-ci.
        XCTAssertNil(try KeychainKeyStore(service: "essai.autre", backend: trousseau).currentKey())
        XCTAssertThrowsError(try store.add(SymmetricKey(size: .bits128)), "seules les clés de 256 bits sont rangées")
    }

    /// Un trousseau verrouillé n'est jamais pris pour un trousseau vide : aucune clé n'est créée à la place de l'ancienne.
    func testLockedKeychainIsAnErrorNeverAnAbsence() async throws {
        let first = try store.createKey()
        let writes = trousseau.writes
        trousseau.locked = true
        XCTAssertThrowsError(try store.currentKey())
        XCTAssertThrowsError(try store.key(id: ArchiveFormat.keyID(first)))
        XCTAssertThrowsError(try store.allKeys())
        XCTAssertThrowsError(try store.createKey())
        let engine = ArchiveEngine(folder: folder, sources: [], drive: FauxDrive(), keys: store)
        do {
            _ = try await engine.recoveryCodes()
            XCTFail("aucun code ne s'affiche avec un trousseau verrouillé")
        } catch {}
        XCTAssertEqual(trousseau.writes, writes, "rien n'est écrit")
        trousseau.locked = false
        XCTAssertEqual(try store.currentKey(), first)
        let codes = try await engine.recoveryCodes()
        XCTAssertEqual(codes, [RecoveryCode.encode(first)])
    }

    func testItemThatDoesNotMatchItsNameIsRefused() throws {
        let first = try store.createKey()
        let name = ArchiveFormat.hex(ArchiveFormat.keyID(first))
        trousseau.items["\(service)|\(name)"] = Fixe.autreCle.withUnsafeBytes { Data($0) }
        XCTAssertThrowsError(try store.currentKey()) {
            guard case ArchiveError.storage = $0 else { return XCTFail("\($0)") }
        }
        trousseau.items["\(service)|\(name)"] = Data([1, 2, 3])
        XCTAssertThrowsError(try store.key(id: ArchiveFormat.keyID(first)))
    }

    func testCurrentDesignationOfAMissingKeyIsAnErrorNotANewKey() async throws {
        trousseau.items["\(service)|courante"] = ArchiveFormat.keyID(Fixe.cle)
        XCTAssertThrowsError(try store.currentKey()) {
            guard case ArchiveError.storage = $0 else { return XCTFail("\($0)") }
        }
        let engine = ArchiveEngine(folder: folder, sources: [], drive: FauxDrive(), keys: store)
        do {
            _ = try await engine.recoveryCodes()
            XCTFail("aucune clé ne remplace en silence une clé disparue")
        } catch {}
        XCTAssertEqual(trousseau.writes, 0)
    }

    /// La clé est écrite avant d'être désignée : un arrêt entre les deux ne perd rien.
    func testStopBetweenTheKeyAndItsDesignationLosesNothing() throws {
        trousseau.writesLeft = 1
        XCTAssertThrowsError(try store.createKey())
        trousseau.writesLeft = nil
        XCTAssertNil(try store.currentKey())
        let orphan = try XCTUnwrap(try store.allKeys().first, "la clé écrite reste dans le trousseau")
        let next = try store.createKey()
        XCTAssertEqual(try store.currentKey(), next)
        XCTAssertEqual(Set(try store.allKeys().map(ArchiveFormat.keyID)), [ArchiveFormat.keyID(orphan), ArchiveFormat.keyID(next)])
    }

    func testForeignEntriesAreIgnoredWhenListingKeys() throws {
        let first = try store.createKey()
        trousseau.items["\(service)|autre entrée"] = Data([1])
        trousseau.items["\(service)|abcd"] = Data([2])
        XCTAssertEqual(try store.allKeys(), [first])
    }

    /// Attributs de l'élément réellement demandé au trousseau d'iOS : cet appareil seulement, jamais synchronisé.
    func testItemsAreForThisDeviceOnlyAndNeverSynchronized() throws {
        let item = SystemKeychain.item(Data([1]), service: "s", account: "a")
        XCTAssertEqual(item[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(item[kSecAttrService as String] as? String, "s")
        XCTAssertEqual(item[kSecAttrAccount as String] as? String, "a")
        XCTAssertEqual(item[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(item[kSecValueData as String] as? Data, Data([1]))
        XCTAssertNil(item[kSecAttrAccessGroup as String], "aucun groupe partagé n'est demandé")
        XCTAssertEqual(KeychainKeyStore.service, "fr.webup.glucoprot.archive")
    }
}
