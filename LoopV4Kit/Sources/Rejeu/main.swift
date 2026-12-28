// Rejeu fidèle (lots A et B de la V106) : outil du Mac, relançable chaque semaine. Rien ici ne tourne dans
// l'application, rien ne parle à une pompe, rien ne change un réglage.
//
// Usage : rejeu <dossier-releves> <du AAAA-MM-JJ> <au AAAA-MM-JJ> <dossier-sortie> [fidelite|pistes]
//   fidelite (défaut) : contrôle de fidélité seul.
//   pistes : contrôle de fidélité, puis mesure des pistes P1 à P3 (annoncée non fiable si la fidélité manque).
// Lit, sans rien y écrire, <dossier-releves>/boucles, repas, actions, insuline et reglages.
// Écrit seulement dans <dossier-sortie>, qui doit être hors de tout dépôt Git : resume.txt (totaux), detail.txt
// (relevés datés, à ne jamais sortir du dossier de mesure) et liens/ (liens vers les relevés).
// Codes de sortie : 0 fidélité atteinte ; 3 fidélité non atteinte (rejeu « non exploitable ») ; 1 ou 2 erreur.
import Foundation
import LoopV4Kit
import RejeuKit

setenv("TZ", "Europe/Paris", 1)

func fail(_ text: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

let usage = "usage : rejeu <dossier-releves> <du AAAA-MM-JJ> <au AAAA-MM-JJ> <dossier-sortie> [fidelite|pistes]"
let args = CommandLine.arguments
guard args.count == 5 || args.count == 6 else { fail(usage, code: 2) }
let mode = args.count == 6 ? args[5] : "fidelite"
guard ["fidelite", "pistes"].contains(mode) else { fail(usage, code: 2) }
let data = URL(fileURLWithPath: args[1])
let days = ReplayData.days(from: args[2], to: args[3])
guard !days.isEmpty else { fail("fenêtre de dates illisible ou vide. " + usage, code: 2) }
let out = URL(fileURLWithPath: args[4])
guard !ReplayData.isInsideGitWorkTree(out) else {
    fail("refus : le dossier de sortie est dans un dépôt Git, aucun relevé ne s'y écrit.", code: 2)
}

let fm = FileManager.default
do {
    try fm.createDirectory(at: out, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: out.path)
} catch { fail("dossier de sortie impossible à préparer : \(error.localizedDescription)", code: 1) }

func write(_ text: String, _ name: String) {
    let file = out.appendingPathComponent(name)
    guard fm.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
        fail("écriture impossible : \(file.path)", code: 1)
    }
}

let loaded: (inputs: [GhostInput], unreadableDays: [String])
do { loaded = try ReplayData.loadInputs(dataDirectory: data, days: days, scratch: out.appendingPathComponent("liens")) }
catch { fail("relevés illisibles : \(error.localizedDescription)", code: 1) }
guard !loaded.inputs.isEmpty else { fail("aucune boucle sur la fenêtre demandée.", code: 1) }

let actions = ReplayData.actions(directory: data.appendingPathComponent("actions"), days: days)
let insulin = ReplayData.insulinLog(directory: data.appendingPathComponent("insuline"))
let real = ReplayData.realDoses(actions: actions, insulin: insulin, days: days)
var config = ReplayConfig(settings: ReplayData.settings(dataDirectory: data), variant: .reference,
                          events: ReplayData.events(actions: actions),
                          announcements: ReplayData.announcements(dataDirectory: data))
config.settingsHistory = ReplayData.settingsHistory(dataDirectory: data)

let result = ReplayRunner.run(loaded.inputs, config: config)
let fidelity = ReplayReport.fidelity(from: args[2], to: args[3], days: days.count, inputs: loaded.inputs, config: config,
                                     result: result, real: real, actions: actions,
                                     lowPredictionLimit: HypoGuardSettingsStore().lowPredictionLimit)
var summary = fidelity.summary
var detail = fidelity.detail
if !loaded.unreadableDays.isEmpty {
    summary += "Jours dont les boucles sont illisibles : \(loaded.unreadableDays.count).\n"
}
if mode == "pistes" {
    let measure = ReplayRunner.measure(loaded.inputs, config: config,
                                       variants: [.p1Single, .p1Intermediate, .p2, .p3])
    summary += "\n" + ReplayReport.tracks(base: measure.base, tracks: measure.tracks, reliable: fidelity.corrections.reached)
    detail += ReplayReport.trackDetail(base: measure.base, tracks: measure.tracks)
}
write(summary, "resume.txt")
write(detail, "detail.txt")
print(summary, terminator: "")
exit(fidelity.corrections.reached ? 0 : 3)
