import CryptoKit
import Foundation

/// Résultat du contrôle d'un dossier de lots.
public struct ArchiveChainReport: Equatable, Sendable {
    /// Fichiers de lot dont l'en-tête se lit.
    public var lots = 0
    /// Lots déchiffrés et authentifiés avec une clé connue.
    public var authenticated = 0
    /// Lots dont la clé n'est pas disponible : leur contenu n'est tenu que par l'empreinte portée par le lot suivant.
    public var withoutKey = 0
    /// Enregistrements relus dans les lots authentifiés.
    public var events = 0
    /// Rang le plus élevé tel que les lots 1 à ce rang sont tous présents une seule fois, bien formés, reliés entre
    /// eux, conformes au manifeste s'il est fourni et authentifiés si leur clé est connue.
    public var intactThrough = 0
    /// Ce qui ne va pas, en phrases. Vide : l'archive est intègre, dans l'ordre et sans trou.
    public var problems: [String] = []

    public var isIntact: Bool { problems.isEmpty }
}

/// Contrôle et relecture d'une archive : intégrité de chaque lot, ordre, absence de trou.
///
/// Chaque lot porte dans son en-tête authentifié son rang et le SHA-256 du fichier du lot précédent. Un lot retiré
/// (trou), ajouté, remplacé, modifié ou déplacé casse donc la suite. Deux choses ne se voient pas dans les fichiers
/// eux-mêmes sans la clé : la disparition des DERNIERS lots et la modification du dernier lot, qu'aucun lot suivant
/// ne tient. Elles se voient en comparant au manifeste (`expected`), ou avec la clé pour la modification.
public enum ArchiveChain {
    /// Fichiers de lots d'un dossier (noms écrits par ce module), sans ordre garanti.
    public static func lotFiles(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("gp-") && $0.hasSuffix(".gpar") }.sorted().map { folder.appendingPathComponent($0) }
    }

    struct Entry {
        var url: URL
        var data: Data
        var header: ArchiveHeader
        var digest: Data
    }

    /// Sans clé : en-têtes, rangs de 1 à N sans trou ni doublon, empreinte du lot précédent, manifeste.
    /// Avec `keys` : chaque lot dont la clé est connue est en plus déchiffré et authentifié.
    public static func verify(folder: URL, keys: ArchiveKeyStore? = nil, expected: [ArchiveLot]? = nil) -> ArchiveChainReport {
        inspect(folder: folder, keys: keys, expected: expected).report
    }

    /// Contrôle d'une copie du Mac contre ses reçus : taille, empreinte et identifiant de chaque lot reçu. Dans les
    /// fichiers eux-mêmes, aucune empreinte ne tient le dernier lot : les reçus le couvrent, comme tout manifeste.
    public static func verify(folder: URL, receipts: MacReceipts) -> ArchiveChainReport {
        let lines = receipts.receipts.map {
            ArchiveLot(sequence: $0.sequence, batchID: $0.batchID, source: "", fileName: $0.fileName, createdAt: $0.verifiedAt,
                       periodStart: $0.verifiedAt, periodEnd: $0.verifiedAt, size: $0.size, sha256: $0.sha256, keyID: "")
        }
        return verify(folder: folder, expected: lines)
    }

    /// Relit tous les lots dans l'ordre. Refuse tout si un seul lot manque, est abîmé ou n'est pas authentifié :
    /// rien n'est rendu d'une archive douteuse.
    public static func restore(folder: URL, keys: ArchiveKeyStore, expected: [ArchiveLot]? = nil) throws -> [ArchivePayload] {
        let result = inspect(folder: folder, keys: keys, expected: expected)
        if let problem = result.report.problems.first { throw ArchiveError.verification(problem) }
        guard result.report.lots > 0 else { throw ArchiveError.verification("aucun lot dans ce dossier") }
        guard result.report.withoutKey == 0, result.payloads.count == result.report.lots else { throw ArchiveError.missingKey }
        return result.payloads
    }

    static func inspect(folder: URL, keys: ArchiveKeyStore?, expected: [ArchiveLot]?)
        -> (report: ArchiveChainReport, payloads: [ArchivePayload]) {
        var report = ArchiveChainReport()
        var payloads: [ArchivePayload] = []
        var entries: [Entry] = []
        for url in lotFiles(in: folder) {
            do {
                // Un fichier « à la demande », absent du disque, n'est pas une copie : il n'est pas lu.
                guard !ArchiveFiles.isDataless(url) else { throw ArchiveError.verification("fichier « à la demande », absent du disque") }
                let data = try Data(contentsOf: url)
                entries.append(Entry(url: url, data: data, header: try ArchiveFormat.header(of: data),
                                     digest: ArchiveFormat.sha256(data)))
            } catch {
                report.problems.append("\(url.lastPathComponent) : \(error.localizedDescription)")
            }
        }
        report.lots = entries.count
        entries.sort { ($0.header.sequence, $0.url.lastPathComponent) < ($1.header.sequence, $1.url.lastPathComponent) }
        let manifest = Dictionary((expected ?? []).map { ($0.sequence, $0) }, uniquingKeysWith: { first, _ in first })

        var next = 1
        var previous = ArchiveFormat.firstDigest
        // Un fichier illisible ne donne pas de rang : il laisse un trou, vu plus bas à sa place dans la suite.
        var broken = false
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            let sequence = entry.header.sequence
            let twins = entries[index...].prefix { $0.header.sequence == sequence }
            index += twins.count
            var sound = true
            if twins.count > 1 {
                report.problems.append("Le rang \(sequence) est porté par \(twins.count) fichiers : un lot a été copié ou ajouté.")
                sound = false
            }
            if sequence != next {
                report.problems.append(sequence == next + 1
                    ? "Le lot de rang \(next) manque."
                    : "Les lots de rang \(next) à \(sequence - 1) manquent.")
                sound = false
            } else if entry.header.previousDigest != previous {
                report.problems.append("Le lot de rang \(sequence) ne suit pas le lot de rang \(sequence - 1) présent : l'un des deux a été remplacé ou modifié.")
                sound = false
            }
            if expected != nil, twins.count == 1 {
                if let line = manifest[sequence] {
                    if line.sha256 != ArchiveFormat.hex(entry.digest) || line.size != entry.data.count || line.batchID != entry.header.batchID.hex {
                        report.problems.append("Le lot de rang \(sequence) diffère du manifeste (taille, empreinte ou identifiant).")
                        sound = false
                    }
                } else {
                    report.problems.append("Le lot de rang \(sequence) n'est pas dans le manifeste.")
                    sound = false
                }
            }
            if let keys, twins.count == 1 {
                do {
                    if let key = try keys.key(id: entry.header.keyID) {
                        let payload = try ArchivePayload.decode(ArchiveFormat.open(entry.data, key: key))
                        guard payload.source == entry.header.source, !payload.events.isEmpty else {
                            throw ArchiveError.malformed("contenu incohérent avec l'en-tête")
                        }
                        report.authenticated += 1
                        report.events += payload.events.count
                        payloads.append(payload)
                    } else {
                        report.withoutKey += 1
                    }
                } catch {
                    report.problems.append("Lot de rang \(sequence) : \(error.localizedDescription)")
                    sound = false
                }
            }
            if !sound { broken = true }
            if !broken { report.intactThrough = sequence }
            next = sequence + 1
            previous = twins.count == 1 ? entry.digest : Data()
        }
        if let expected {
            let present = Set(entries.map(\.header.sequence))
            let missing = expected.map(\.sequence).filter { !present.contains($0) && $0 >= next }
            if let first = missing.first, let last = missing.last {
                report.problems.append(first == last
                    ? "Le lot de rang \(first), inscrit au manifeste, manque."
                    : "Les lots de rang \(first) à \(last), inscrits au manifeste, manquent.")
            }
        }
        return (report, payloads)
    }
}

extension ArchiveFiles {
    /// Vrai pour un fichier « à la demande » d'un service en ligne : son contenu n'est pas sur le disque.
    static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        return isDataless(flags: info.st_flags)
    }

    static func isDataless(flags: UInt32) -> Bool { flags & UInt32(SF_DATALESS) != 0 }
}
