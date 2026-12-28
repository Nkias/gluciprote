import Foundation
import GlucoprotArchive

// Outil Mac des archives Gluciprote. Il n'a ni clé ni réseau, et les dossiers sont toujours donnés explicitement.
//
//   gpar-mac copier <dossier tiré de l'iPhone> <dossier privé du Mac>
//       vérifie les lots tirés, les copie, contrôle la copie entière puis écrit les reçus (recus-mac.json)
//   gpar-mac verifier <dossier de lots>
//       contrôle sans clé : en-têtes, ordre, absence de trou, empreinte de chaque lot précédent, et reçus du Mac
//       (recus-mac.json) quand le dossier en contient : eux seuls couvrent le dernier lot
//
// Le déchiffrement se fait avec le lecteur indépendant gluciprote/archive/lire-archive.py et le code de récupération.

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("\(text)\n".utf8))
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let usage = "Usage : gpar-mac copier <dossier tiré de l'iPhone> <dossier privé du Mac>\n        gpar-mac verifier <dossier de lots>"

switch arguments.first {
case "copier" where arguments.count == 3:
    do {
        let report = try await MacCopier.run(from: URL(fileURLWithPath: arguments[1], isDirectory: true),
                                             to: URL(fileURLWithPath: arguments[2], isDirectory: true))
        print("Lots copiés pendant ce passage : \(report.copied)")
        print("Lots vérifiés sur le Mac : \(report.verified)")
        for failure in report.failures { print("Refus : \(failure)") }
        exit(report.failures.isEmpty ? 0 : 1)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
case "verifier" where arguments.count == 2:
    let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let report: ArchiveChainReport
    var uncovered = false
    do {
        if let receipts = try MacCopier.storedReceipts(in: folder) {
            print("Contrôle contre les reçus du Mac : \(receipts.receipts.count) lots reçus.")
            report = ArchiveChain.verify(folder: folder, receipts: receipts)
        } else {
            report = ArchiveChain.verify(folder: folder)
            uncovered = true
        }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
    print("Lots lus : \(report.lots)")
    print("Suite intacte jusqu'au rang : \(report.intactThrough)")
    for problem in report.problems { print("Refus : \(problem)") }
    if report.lots == 0 { print("Refus : aucun lot dans ce dossier.") }
    if uncovered, report.isIntact, report.lots > 0 {
        // Chaque lot porte l'empreinte du précédent : rien, dans les fichiers, ne tient le dernier.
        print("Aucun reçu dans ce dossier : le dernier lot (rang \(report.intactThrough)) n'est couvert par aucune empreinte. Seuls un manifeste ou le code de récupération prouvent qu'il n'a pas changé et qu'aucun lot ne manque après lui.")
    }
    exit(report.isIntact && report.lots > 0 ? 0 : 1)
default:
    fail(usage)
}
