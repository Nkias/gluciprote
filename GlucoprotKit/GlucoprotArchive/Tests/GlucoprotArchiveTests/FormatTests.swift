import CryptoKit
import XCTest
@testable import GlucoprotArchive

final class FormatTests: ArchiveTestCase {
    private let clair = Data("contenu fictif répété répété répété répété".utf8)
    private let identifiant = ArchiveBatchID(Data(repeating: 7, count: 16))

    private func lot(sequence: Int = 1, previous: Data = ArchiveFormat.firstDigest, source: String = "essai",
                     key: SymmetricKey = Fixe.cle) throws -> Data {
        try ArchiveFormat.seal(clair, key: key, batchID: identifiant, sequence: sequence, previousDigest: previous,
                               source: source, createdAt: Fixe.t0)
    }

    /// CryptoKit rend bien l'AES-256-GCM standard : vecteur public n° 16 de la spécification GCM (McGrew et Viega),
    /// nonce de 12 octets, données associées, étiquette de 16 octets. Le lecteur Python passe le même vecteur.
    func testKnownAnswerOfTheGCMSpecification() throws {
        let key = SymmetricKey(data: Fixe.hex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308"))
        let nonce = try AES.GCM.Nonce(data: Fixe.hex("cafebabefacedbaddecaf888"))
        let plain = Fixe.hex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                             + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
        let associated = Fixe.hex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
        let box = try AES.GCM.seal(plain, using: key, nonce: nonce, authenticating: associated)
        XCTAssertEqual(box.ciphertext, Fixe.hex("522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
                                                + "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"))
        XCTAssertEqual(box.tag, Fixe.hex("76fc6ece0f4e1768cddf8853bb2d551b"))
    }

    func testRoundTripAndHeader() throws {
        let previous = ArchiveFormat.sha256(Data("lot précédent fictif".utf8))
        let sealed = try lot(sequence: 5, previous: previous)
        let header = try ArchiveFormat.header(of: sealed)
        XCTAssertEqual(header.version, 1)
        XCTAssertEqual(header.source, "essai")
        XCTAssertEqual(header.batchID, identifiant)
        XCTAssertEqual(header.keyID, ArchiveFormat.keyID(Fixe.cle))
        XCTAssertEqual(header.sequence, 5)
        XCTAssertEqual(header.previousDigest, previous)
        XCTAssertEqual(header.createdAt, Fixe.t0)
        XCTAssertEqual(header.plaintextLength, clair.count)
        XCTAssertEqual(header.length + header.ciphertextLength + 16, sealed.count)
        XCTAssertEqual(try ArchiveFormat.open(sealed, key: Fixe.cle), clair)
        XCTAssertNil(sealed.range(of: Data("fictif".utf8)), "aucun texte clair dans le lot")
        // Un lot lu dans une tranche d'un tampon plus grand (indices décalés) se lit de la même façon.
        let slice = (Data([1, 2, 3]) + sealed).dropFirst(3)
        XCTAssertEqual(try ArchiveFormat.open(slice, key: Fixe.cle), clair)
    }

    /// La disposition écrite dans la documentation est celle du code, dans les deux sens.
    func testLayoutIsTheDocumentedOne() throws {
        // Lot écrit à la main, lu par le module.
        let manuel = try Fabrique.lot(clair: clair)
        XCTAssertEqual(try ArchiveFormat.open(manuel, key: Fixe.cle), clair)
        XCTAssertEqual(try ArchiveFormat.header(of: manuel).sequence, 1)
        // Lot écrit par le module, ouvert à la main avec CryptoKit seul.
        let sealed = try lot()
        let debut = 105 + 5 + 12
        XCTAssertEqual(sealed.prefix(4), Data("GPAR".utf8))
        XCTAssertEqual(Array(sealed[4..<8]), [1, 1, 0, 0])
        XCTAssertEqual(sealed[104], 5)
        XCTAssertEqual(sealed.subdata(in: 105..<110), Data("essai".utf8))
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: sealed.subdata(in: 110..<122)),
                                        ciphertext: sealed.subdata(in: debut..<sealed.count - 16), tag: sealed.suffix(16))
        let comprime = try AES.GCM.open(box, using: Fixe.cle, authenticating: sealed.prefix(debut))
        XCTAssertEqual(try (comprime as NSData).decompressed(using: .zlib) as Data, clair)
    }

    func testNonceIsUniquePerSeal() throws {
        let a = try ArchiveFormat.header(of: lot()), b = try ArchiveFormat.header(of: lot())
        XCTAssertEqual(a.nonce.count, 12)
        XCTAssertNotEqual(a.nonce, b.nonce)
    }

    /// Chaque octet est authentifié : en-tête, rang, empreinte du précédent, nonce, texte chiffré et étiquette.
    func testEveryAlteredByteIsRefused() throws {
        let sealed = try lot(sequence: 2, previous: ArchiveFormat.sha256(Data("précédent".utf8)))
        for index in sealed.indices {
            var altered = sealed
            altered[index] ^= 1
            XCTAssertThrowsError(try ArchiveFormat.open(altered, key: Fixe.cle), "octet \(index)")
        }
    }

    func testEveryTruncationAndAnyExtensionIsRefused() throws {
        let sealed = try lot()
        for length in 0..<sealed.count {
            XCTAssertThrowsError(try ArchiveFormat.open(Data(sealed.prefix(length)), key: Fixe.cle), "longueur \(length)")
            XCTAssertThrowsError(try ArchiveFormat.header(of: Data(sealed.prefix(length))), "longueur \(length)")
        }
        XCTAssertThrowsError(try ArchiveFormat.open(sealed + Data([0]), key: Fixe.cle))
        XCTAssertThrowsError(try ArchiveFormat.open(Data(), key: Fixe.cle))
    }

    func testUnknownVersionIsNamed() throws {
        var future = try lot()
        future[4] = 2
        XCTAssertThrowsError(try ArchiveFormat.header(of: future)) {
            XCTAssertEqual($0 as? ArchiveError, .unknownVersion(2))
        }
        // Une version future peut avoir un en-tête plus court : elle reste nommée, pas « tronquée ».
        XCTAssertThrowsError(try ArchiveFormat.header(of: Data("GPAR".utf8) + Data([9, 0, 0]))) {
            XCTAssertEqual($0 as? ArchiveError, .unknownVersion(9))
        }
        XCTAssertThrowsError(try ArchiveFormat.open(try Fabrique.lot(clair: clair, compression: 2), key: Fixe.cle)) {
            guard case ArchiveError.malformed = $0 else { return XCTFail("compression inconnue : \($0)") }
        }
        XCTAssertThrowsError(try ArchiveFormat.header(of: Data("ZZZZ".utf8) + Data(count: 200))) {
            guard case ArchiveError.malformed = $0 else { return XCTFail("autre fichier : \($0)") }
        }
    }

    func testWrongKeyIsRefused() throws {
        let sealed = try lot()
        XCTAssertThrowsError(try ArchiveFormat.open(sealed, key: Fixe.autreCle)) {
            XCTAssertEqual($0 as? ArchiveError, .wrongKey)
        }
        // Identifiant de clé maquillé : la mauvaise clé échoue alors au contrôle d'authenticité.
        var forged = sealed
        forged.replaceSubrange(8..<24, with: ArchiveFormat.keyID(Fixe.autreCle))
        XCTAssertThrowsError(try ArchiveFormat.open(forged, key: Fixe.autreCle)) {
            XCTAssertEqual($0 as? ArchiveError, .authentication)
        }
    }

    func testChainFieldsMustBeCoherent() throws {
        let digest = ArchiveFormat.sha256(Data("x".utf8))
        XCTAssertThrowsError(try lot(sequence: 0))
        XCTAssertThrowsError(try lot(sequence: -1))
        XCTAssertThrowsError(try lot(sequence: 1, previous: digest), "le premier lot n'a pas de précédent")
        XCTAssertThrowsError(try lot(sequence: 2), "un lot suivant nomme son précédent")
        XCTAssertThrowsError(try lot(sequence: 2, previous: Data(count: 31)))
        XCTAssertNoThrow(try lot(sequence: 2, previous: digest))
        // Les mêmes règles à la lecture, sur des lots écrits à la main.
        XCTAssertThrowsError(try ArchiveFormat.header(of: try Fabrique.lot(clair: clair, rang: 0)))
        XCTAssertThrowsError(try ArchiveFormat.header(of: try Fabrique.lot(clair: clair, rang: 1, precedent: digest)))
        XCTAssertThrowsError(try ArchiveFormat.header(of: try Fabrique.lot(clair: clair, rang: 3)))
        XCTAssertThrowsError(try ArchiveFormat.header(of: try Fabrique.lot(clair: clair, rang: UInt64.max, precedent: digest)))
        XCTAssertThrowsError(try ArchiveFormat.header(of: try Fabrique.lot(clair: clair, creation: UInt64.max)))
    }

    func testSourceNamesAreStrict() throws {
        for bad in ["", "Essai", "a/b", "../x", "é", "a b", "a-b", String(repeating: "a", count: 33)] {
            XCTAssertThrowsError(try lot(source: bad), bad)
            XCTAssertFalse(ArchiveFormat.isValidSource(bad), bad)
        }
        for good in ["essai", "sante.glycemie", "a1", String(repeating: "a", count: 32)] {
            XCTAssertNoThrow(try lot(source: good), good)
        }
        XCTAssertThrowsError(try ArchiveFormat.header(of: try Fabrique.lot(clair: clair, source: "A/..")))
    }

    func testOnlyKeysOf256BitsAreAccepted() throws {
        let short = SymmetricKey(size: .bits128)
        XCTAssertThrowsError(try lot(key: short))
        XCTAssertThrowsError(try ArchiveFormat.open(try lot(), key: short))
    }

    func testRefusedContents() throws {
        XCTAssertThrowsError(try ArchiveFormat.seal(Data(), key: Fixe.cle, batchID: identifiant, sequence: 1,
                                                    previousDigest: ArchiveFormat.firstDigest, source: "essai", createdAt: Fixe.t0))
        XCTAssertThrowsError(try ArchiveFormat.seal(clair, key: Fixe.cle, batchID: ArchiveBatchID(Data(count: 15)), sequence: 1,
                                                    previousDigest: ArchiveFormat.firstDigest, source: "essai", createdAt: Fixe.t0))
        XCTAssertThrowsError(try ArchiveFormat.seal(clair, key: Fixe.cle, batchID: identifiant, sequence: 1,
                                                    previousDigest: ArchiveFormat.firstDigest, source: "essai",
                                                    createdAt: Date(timeIntervalSince1970: -5)))
    }

    /// Un lot authentique qui annonce une petite longueur mais se décompresse en beaucoup plus est refusé sans
    /// allouer plus que la longueur annoncée.
    func testDecompressionIsBoundedByTheAnnouncedLength() throws {
        let gros = Data(count: 1_000_000)
        let menteur = try Fabrique.lot(clair: gros, longueurAnnoncee: 10)
        XCTAssertThrowsError(try ArchiveFormat.open(menteur, key: Fixe.cle)) {
            guard case ArchiveError.malformed = $0 else { return XCTFail("\($0)") }
        }
        let court = try Fabrique.lot(clair: clair, longueurAnnoncee: UInt64(clair.count + 1))
        XCTAssertThrowsError(try ArchiveFormat.open(court, key: Fixe.cle))
        XCTAssertEqual(try ArchiveFormat.open(try Fabrique.lot(clair: gros), key: Fixe.cle), gros)
    }

    func testRecoveryCode() throws {
        let code = RecoveryCode.encode(Fixe.cle)
        // Valeur attendue calculée à part par Python (base64.b32encode) : voir gluciprote/archive/tests.
        XCTAssertEqual(code, "GPK1 BPIU 5SAA AEBA GBAF AYDQ QCIK BMGA 2DQP CAIR EEYU CULB OGAZ DINR YHI6 D4KN JF5T")
        XCTAssertFalse(code.contains("-"))
        XCTAssertEqual(code.split(separator: " ").count, 17)
        XCTAssertEqual(try RecoveryCode.decode(code), Fixe.cle)
        XCTAssertEqual(try RecoveryCode.decode("  " + code.lowercased().replacingOccurrences(of: " ", with: "\n")), Fixe.cle)
        // Une faute de frappe sur n'importe quel caractère est détectée.
        let characters = Array(code)
        for index in characters.indices where characters[index] != " " {
            var typo = characters
            typo[index] = typo[index] == "A" ? "B" : "A"
            XCTAssertThrowsError(try RecoveryCode.decode(String(typo)), "caractère \(index)")
        }
        XCTAssertThrowsError(try RecoveryCode.decode("GPK1 ABCD"))
        XCTAssertThrowsError(try RecoveryCode.decode(""))
        XCTAssertThrowsError(try RecoveryCode.decode(code.replacingOccurrences(of: "GPK1", with: "GPK2")))
        XCTAssertThrowsError(try RecoveryCode.decode(code + " AAAA"))
    }

    func testRotationKeepsOldKeys() throws {
        let keys = MemoryKeyStore()
        XCTAssertNil(try keys.currentKey())
        let first = try keys.createKey()
        let second = try keys.createKey()
        XCTAssertEqual(first.bitCount, 256)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try keys.currentKey(), second)
        XCTAssertEqual(try keys.key(id: ArchiveFormat.keyID(first)), first)
        XCTAssertEqual(try keys.allKeys().count, 2)
    }
}
