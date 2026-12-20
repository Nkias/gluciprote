import SwiftUI
import LocalAuthentication

// Section « Vérification de la pompe » des réglages (Réglages > Modes), spec v98 1.9.
// Affichage et boutons seulement : rien ici n'envoie d'insuline. Chaque bouton passe par Face ID ; l'action elle-même
// (correction du journal de Loop) est branchée par Loop dans `PumpCheckCommands`.

/// Passerelle vers Loop, branchée au démarrage (tâche 24) : le paquet ne connaît pas le journal des doses de Loop.
public final class PumpCheckCommands: @unchecked Sendable {
    public static let shared = PumpCheckCommands()

    /// Confirmation d'une correction « moins » (identifiant de l'écart).
    public var confirm: ((String) -> Void)?
    public var decline: ((String) -> Void)?
    /// « Annuler la correction » (identifiant de l'écart).
    public var undo: ((String) -> Void)?
    /// Patch en cours, nil si inconnu.
    public var currentPatch: (() -> Int?)?

    public init() {}
}

/// Interrupteur de la lecture de l'historique de la pompe (v98). Même clé et même suite (réglages du groupe partagé)
/// que le pilote Medtrum (`HistorySchedule.switchKey`) : `true` = lecture coupée. Absente : la lecture est permise.
/// Couper la lecture n'arrête rien d'autre : ni les ordres, ni la boucle ; la vérification n'a simplement plus rien de
/// neuf à comparer.
public enum PumpHistorySwitch {
    public static let key = "loopv4.pumpHistoryOff"

    public static func isReadingEnabled(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) -> Bool {
        !(defaults ?? .standard).bool(forKey: key)
    }

    public static func setReadingEnabled(_ enabled: Bool,
                                         defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        (defaults ?? .standard).set(!enabled, forKey: key)
    }
}

public struct PumpCheckSummary: Equatable {
    public var stateLine: String
    public var lastReadLine: String
    public var countLine: String
    /// « Taille des journaux : 340 Mo » (`JournalSizes`).
    public var sizeLine: String
    /// « Durée des boucles : médiane 1,2 s, maximum 8 s (7 jours) » (`LoopTiming`).
    public var timingLine: String
    /// « Réglages partagés : 12 Ko » (`SharedDefaultsBudget`).
    public var sharedLine: String
}

public struct PumpCheckSettingsSection: View {
    @State private var entries: [PumpCheckEntry] = []
    @State private var summary: PumpCheckSummary?
    @State private var authenticationError: String?
    @State private var readingEnabled = PumpHistorySwitch.isReadingEnabled()

    public init() {}

    /// Les lignes de l'état : phase, dernière lecture, écarts, durée des boucles, réglages partagés, taille des journaux.
    /// - Parameters:
    ///   - journalSize: octets des journaux (`JournalSizes.total`, dossier de l'App Group en entier).
    ///   - loopSeconds: médiane et maximum des durées de boucle sur 7 jours (`LoopTiming.summary`), nil sans mesure.
    ///   - sharedLine: ligne de `SharedDefaultsBudget.line`.
    public static func summary(journal: PumpCheckJournal, now: Date, timeZone: TimeZone, currentPatch: Int?,
                               journalSize: Int64, loopSeconds: (median: TimeInterval, max: TimeInterval)? = nil,
                               sharedLine: String = "") -> PumpCheckSummary {
        let phase = PumpCheckPolicy.phase(startedAt: journal.startedAt, now: now, currentPatch: currentPatch,
                                          matchedPatches: journal.matchedPatches)
        let all = journal.entries
        let corrected = all.filter { isCorrected($0) }.count
        return PumpCheckSummary(stateLine: phase.label,
                                lastReadLine: lastReadLine(journal.lastSuccessfulCheck, now: now, timeZone: timeZone),
                                countLine: "Écarts trouvés : \(all.count)" + (all.isEmpty ? "" : ", dont \(corrected) corrigé\(corrected > 1 ? "s" : "")"),
                                sizeLine: "Taille des journaux : " + JournalSizes.text(journalSize),
                                timingLine: timingLine(loopSeconds), sharedLine: sharedLine)
    }

    static func timingLine(_ seconds: (median: TimeInterval, max: TimeInterval)?) -> String {
        guard let seconds, seconds.max > 0 else { return "Durée des boucles : aucune mesure" }
        let n: (Double) -> String = { LoopActions.number($0, digits: 1) }
        return "Durée des boucles : médiane \(n(seconds.median)) s, maximum \(n(seconds.max)) s (7 jours)"
    }

    public static func isCorrected(_ entry: PumpCheckEntry) -> Bool {
        entry.status == .corrected || (entry.status == .confirmed && entry.appliedAt != nil)
    }

    private static func lastReadLine(_ date: Date?, now: Date, timeZone: TimeZone) -> String {
        guard let date else { return "Aucune lecture réussie" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = PumpCheckPolicy.hour(date, timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return "Dernière lecture réussie : aujourd'hui \(hour)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Dernière lecture réussie : hier \(hour)"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM"
        return "Dernière lecture réussie : le \(formatter.string(from: date)) à \(hour)"
    }

    private func reload() {
        let journal = PumpCheckJournal.shared
        entries = journal.entries.sorted { $0.discrepancy.start > $1.discrepancy.start }
        readingEnabled = PumpHistorySwitch.isReadingEnabled()
        let now = Date()
        let timing = LoopTiming.shared.summary(days: 7, now: now)
        summary = Self.summary(journal: journal, now: now, timeZone: .current,
                               currentPatch: PumpCheckCommands.shared.currentPatch?(),
                               journalSize: JournalSizes.currentTotal(), loopSeconds: timing,
                               sharedLine: SharedDefaultsBudget.line(UserDefaults(suiteName: GhostJournal.appGroup) ?? .standard))
    }

    /// Face ID (ou code de l'iPhone) avant chaque action.
    private func authenticate(_ reason: String, then action: @escaping () -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authenticationError = "Face ID ou code de l'iPhone indisponible : action refusée."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                if ok { action(); reload() } else { authenticationError = "Identification refusée : rien n'a changé." }
            }
        }
    }

    private func statusText(_ entry: PumpCheckEntry) -> String {
        switch entry.status {
        case .observed: return "Observé, rien corrigé"
        case .corrected: return "Corrigée d'après la pompe"
        case .awaitingConfirmation: return "En attente de ta confirmation"
        case .confirmed: return entry.appliedAt == nil ? "Confirmée, appliquée à 6 h" : "Corrigée d'après la pompe"
        case .declined: return "Refusée"
        case .undone: return "Correction annulée"
        }
    }

    public var body: some View {
        Section {
            if let summary {
                Text(summary.stateLine)
                Text(summary.lastReadLine).foregroundStyle(.secondary)
                Text(summary.countLine).foregroundStyle(.secondary)
                Text(summary.timingLine).foregroundStyle(.secondary)
                Text(summary.sharedLine).foregroundStyle(.secondary)
                Text(summary.sizeLine).foregroundStyle(.secondary)
            }
            // Le changement passe par Face ID ; l'interrupteur ne bouge qu'une fois l'identification réussie.
            Toggle("Lire l'historique de la pompe", isOn: Binding(
                get: { readingEnabled },
                set: { newValue in
                    authenticate(newValue ? "Reprendre la lecture de l'historique de la pompe"
                                          : "Couper la lecture de l'historique de la pompe") {
                        PumpHistorySwitch.setReadingEnabled(newValue)
                    }
                }))
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.noticeText).font(.callout)
                    Text(statusText(entry)).font(.caption).foregroundStyle(.secondary)
                    if entry.status == .awaitingConfirmation {
                        Button("Corriger") {
                            authenticate("Corriger l'insuline active d'après la pompe") {
                                PumpCheckCommands.shared.confirm?(entry.id)
                            }
                        }
                    }
                    if PumpCheckSettingsSection.isCorrected(entry) {
                        Button("Annuler la correction") {
                            authenticate("Annuler la correction d'après la pompe") {
                                PumpCheckCommands.shared.undo?(entry.id)
                            }
                        }
                    }
                }
            }
            Button("Revenir en observation") {
                authenticate("Revenir en observation pour une semaine") {
                    PumpCheckJournal.shared.restartObservation(now: Date())
                }
            }
        } header: {
            Text("Vérification de la pompe")
        } footer: {
            Text("Compare ce que Loop croit avoir délivré à l'historique de la pompe. Rien n'est envoyé à la pompe : seul le journal de Loop est corrigé.")
        }
        .onAppear { reload() }
        .alert(authenticationError ?? "", isPresented: Binding(get: { authenticationError != nil },
                                                               set: { if !$0 { authenticationError = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}
