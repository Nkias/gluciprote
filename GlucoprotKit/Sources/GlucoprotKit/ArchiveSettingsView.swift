import GlucoprotArchive
import LocalAuthentication
import SwiftUI

/// Ligne de la Configuration (V106, lot G).
struct ArchiveSettingsLink: View {
    private let model = ArchiveScreenModel.shared

    var body: some View {
        SettingsLink(title: "Archivage et sauvegardes", symbol: "archivebox", color: Theme.neutral, soft: Theme.neutralSoft,
                     value: model.anyEnabled ? "Activé" : "Désactivé") {
            ArchiveSettingsPage()
        }
        // Lecture du fichier d'état seulement : aucune source, aucun accès au trousseau, rien n'est écrit.
        .task { await model.refreshSummary() }
    }
}

struct ArchiveSettingsPage: View {
    private let model = ArchiveScreenModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SettingsPage(title: "Archivage et sauvegardes") {
            ArchiveIntroSection(model: model)
            ArchiveRecoverySection(model: model)
            ArchiveDestinationSection(model: model, destination: .drive)
            ArchiveDestinationSection(model: model, destination: .mac)
            ArchiveActionsSection(model: model)
        }
        .task { await model.refresh() }
        // Le code et sa saisie ne restent jamais à l'écran quand l'app passe à l'arrière-plan ou que la page se ferme.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.hideSecrets() }
        }
        .onDisappear { model.hideSecrets() }
        // Même règle par l'avis du système, qui arrive quel que soit l'hôte de l'écran (Loop ou Gluciprote seule).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.hideSecrets()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            if !model.codes.isEmpty || !model.typed.isEmpty {
                model.hideSecrets()
                model.message = "Une capture d'écran vient d'être prise alors que le code était visible : supprime-la, y compris dans les éléments supprimés récemment."
            }
        }
    }
}

@MainActor
@Observable
final class ArchiveScreenModel {
    static let shared = ArchiveScreenModel()

    var status: ArchiveStatus?
    /// Pour la ligne de la Configuration.
    var anyEnabled = false
    var message: String?
    var busy = false
    /// Codes affichés après authentification locale, le code actuel d'abord. Ils ne sont gardés qu'en mémoire et
    /// retirés dès que l'écran n'est plus au premier plan.
    var codes: [String] = []
    /// Saisie de confirmation, retirée dans les mêmes cas.
    var typed = ""

    func refreshSummary() async {
        anyEnabled = await ArchiveCenter.engine.anyDestinationEnabled()
    }

    func refresh() async {
        do {
            let status = try await ArchiveCenter.engine.status()
            self.status = status
            anyEnabled = status.anyEnabled
            // Une saisie refusée reste à l'écran pour être corrigée ; une saisie acceptée n'a plus à y rester.
            if status.recoveryConfirmed { typed = "" }
        } catch {
            message = error.localizedDescription
        }
    }

    func run(_ action: @escaping @Sendable (ArchiveEngine) async throws -> String?) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            do { message = try await action(ArchiveCenter.engine) } catch { message = error.localizedDescription }
            await refresh()
            busy = false
        }
    }

    /// Change à chaque masquage : un code lu pour une ouverture déjà refermée n'est jamais affiché.
    @ObservationIgnored private(set) var masking = 0

    func hideSecrets() {
        masking += 1
        codes = []
        typed = ""
    }

    /// Affiche les codes lus, sauf si la page a été masquée depuis `opening` (page refermée, application en retrait).
    func reveal(_ read: [String], opening: Int) {
        guard opening == masking else { return }
        codes = read
    }

    /// Le code ne s'affiche qu'après le code de l'iPhone, Face ID ou Touch ID. La première clé est créée ici.
    func showCodes() {
        Task {
            do {
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                                                           localizedReason: "Afficher le code de récupération des archives") else { return }
                // Relevé après l'identification, dont la fenêtre met elle-même l'application en retrait.
                let opening = masking
                reveal(try await ArchiveCenter.engine.recoveryCodes(), opening: opening)
                await refresh()
            } catch {
                message = "Le code reste masqué : \(error.localizedDescription)"
            }
        }
    }

    func confirm() {
        let code = typed
        run { engine in
            try await engine.confirmRecovery(code)
            return "Code confirmé : il redonne bien la clé. Teste puis active une destination."
        }
    }
}

private func archiveCount(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count > 1 ? "s" : "")"
}

private struct ArchiveIntroSection: View {
    let model: ArchiveScreenModel

    private var warnings: [String] {
        (model.status?.coverageWarnings ?? [:]).sorted { $0.key < $1.key }.map(\.value)
    }

    var body: some View {
        Section {
            Text("Les archives sont des copies chiffrées, tenues à part du calcul des doses : elles ne changent rien au fonctionnement de la boucle. Dans cette version, seuls les messages d'alerte sont archivés. Rien n'est lu ni écrit tant que tu n'as pas confirmé le code de récupération, testé puis activé une destination.")
                .font(.footnote)
            if let message = model.message {
                Text(message).font(.footnote.weight(.semibold))
            }
            ForEach(warnings, id: \.self) { warning in
                Text(warning).font(.footnote).foregroundStyle(Theme.danger)
            }
        }
    }
}

private struct ArchiveRecoverySection: View {
    let model: ArchiveScreenModel
    @Environment(\.isSceneCaptured) private var captured

    private var confirmed: Bool { model.status?.recoveryConfirmed == true }
    private var typedCharacters: [Character] { Array(model.typed.uppercased().filter { !$0.isWhitespace }) }
    /// « GPK1 » puis seize groupes de quatre caractères.
    private var typedGroups: Int { min(typedCharacters.count / 4, 17) }
    /// Saisie relue par groupes de quatre, comme sur la copie papier.
    private var typedEcho: String {
        let characters = typedCharacters
        return stride(from: 0, to: characters.count, by: 4)
            .map { String(characters[$0..<min($0 + 4, characters.count)]) }
            .joined(separator: " ")
    }

    var body: some View {
        Section {
            LabeledContent("Code de récupération", value: confirmed ? "Confirmé" : "À confirmer")
            if model.codes.isEmpty {
                Button("Afficher le code") { model.showCodes() }
            } else if captured {
                Text("Le code est masqué pendant un enregistrement ou une recopie d'écran.").font(.footnote)
            } else {
                ForEach(Array(model.codes.enumerated()), id: \.offset) { index, code in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(index == 0 ? "Code actuel" : "Ancien code (anciennes archives)").font(.caption)
                        Text(code).font(.body.monospaced()).privacySensitive()
                    }
                }
                Button("Masquer le code") { model.codes = [] }
            }
            if !confirmed {
                // Champ de saisie sécurisé : iOS y impose son propre clavier (ni clavier tiers, ni dictée, ni
                // suggestion). Le type « code à usage unique » vise à éviter la proposition d'enregistrer la saisie
                // comme un mot de passe. La saisie est relue en dessous, par groupes, comme sur la copie papier.
                SecureField("Ressaisis le code actuel", text: Bindable(model).typed)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                if !model.typed.isEmpty, !captured {
                    Text(typedEcho).font(.footnote.monospaced()).privacySensitive()
                }
                LabeledContent("Groupes saisis", value: "\(typedGroups) sur 17")
                Button("Confirmer le code") { model.confirm() }
                    .disabled(model.typed.isEmpty || model.busy)
            }
        } header: {
            Text("Récupération")
        } footer: {
            Text("Recopie le code à la main sur deux supports gardés hors ligne, dans deux lieux différents. Ne le photographie pas, ne fais pas de capture d'écran et ne le copie dans aucun message ni aucun service en ligne. Ce code est la clé : sans lui, les archives sont illisibles si l'iPhone est perdu. Masque ensuite le code et ressaisis-le ici depuis ta copie papier : c'est elle que tu vérifies. Les espaces et la casse ne comptent pas.")
        }
    }
}

private struct ArchiveDestinationSection: View {
    let model: ArchiveScreenModel
    let destination: ArchiveDestinationID

    private var enabled: Bool { model.status?.isEnabled(destination) == true }
    private var tested: Bool { model.status?.isTested(destination) == true }
    private var ready: Bool { model.status?.recoveryConfirmed == true && tested }
    private var pending: Int { model.status?.pending(destination) ?? 0 }

    private var state: String {
        if !enabled { return tested ? "Désactivée, test réussi" : "Désactivée" }
        if let error = model.status?.lastError(destination) { return error }
        return pending == 0 ? "À jour" : "En attente"
    }

    var body: some View {
        let destination = self.destination
        Section {
            Toggle(destination == .drive ? "Google Drive privé" : "Copie sur le Mac", isOn: Binding(get: { enabled }, set: { on in
                model.run { engine in
                    try await engine.setEnabled(destination, on)
                    return on ? "Destination activée." : "Destination désactivée. Aucune archive n'est supprimée."
                }
            }))
            .disabled(model.busy || (!enabled && !ready))
            LabeledContent("État") { Text(state).multilineTextAlignment(.trailing) }
            LabeledContent("Dernier succès",
                           value: model.status?.lastSuccess(destination)?.formatted(date: .abbreviated, time: .shortened) ?? "Aucun")
            LabeledContent("Lots en attente", value: enabled ? "\(pending)" : "Aucun")
            Button("Tester") {
                model.run { try await $0.test(destination) }
            }
            .disabled(model.busy)
        } header: {
            Text(destination == .drive ? "Google Drive" : "Mac")
        } footer: {
            Text(destination == .drive
                 ? "La connexion au compte Google n'existe pas encore dans cette version : le test le dit, cette destination ne peut pas être activée et rien ne part sur le réseau."
                 : "Le Mac vient chercher les lots chiffrés sur l'iPhone, les vérifie, les copie dans un dossier privé puis rend un reçu. Un lot n'est compté comme copié qu'à la réception de ce reçu. Dans cette version, le reçu revient sur l'iPhone par une commande lancée depuis le Mac : tant qu'il n'est pas revenu, les lots restent en attente. Une destination ne s'active qu'après la confirmation du code et un test réussi.")
        }
    }
}

private struct ArchiveActionsSection: View {
    let model: ArchiveScreenModel

    var body: some View {
        Section {
            Button("Synchroniser maintenant") {
                model.run { engine in
                    let status = try await engine.synchronize(ignoringDelays: true)
                    guard status.anyEnabled else { return "Aucune destination n'est activée : rien n'a été lu ni archivé." }
                    guard status.recoveryConfirmed else {
                        return "Le code de récupération de la clé actuelle n'est pas confirmé : rien de nouveau n'a été archivé."
                    }
                    return "Synchronisation terminée : \(archiveCount(status.lots.count, "lot")) dans l'archive de cet iPhone."
                }
            }
            Button("Restaurer un échantillon") {
                model.run { engine in
                    let sample = try await engine.restoreSample()
                    let start = sample.periodStart.formatted(date: .abbreviated, time: .shortened)
                    let end = sample.periodEnd.formatted(date: .abbreviated, time: .shortened)
                    return "Archive contrôlée : \(archiveCount(sample.lots, "lot")) dans l'ordre et sans trou, \(sample.authenticated) authentifié\(sample.authenticated > 1 ? "s" : ""). Dernier lot relu en mémoire : \(archiveCount(sample.eventCount, "enregistrement")), du \(start) au \(end). Aucun fichier en clair n'a été créé."
                }
            }
        } footer: {
            Text("Lance la synchronisation de préférence en Wi-Fi, l'iPhone en charge. Seuls les messages encore dans la liste au moment de la synchronisation sont archivés : l'historique complet reste dans l'export de la page « Messages d'alerte ». Aucune archive n'est supprimée dans cette version et désactiver une destination ne supprime rien.")
        }
        .disabled(model.busy)
    }
}
