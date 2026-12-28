import SwiftUI
import LocalAuthentication

// Écrans du mode de boucle (§ 2 bis) : bandeau de l'écran principal de Loop (le nom du mode s'y touche pour en
// changer) et choix du mode dans les réglages.
// Affichage et choix seulement : rien ici n'envoie d'insuline. Le choix du mode, du pilote et de l'algorithme est
// repris par LoopModeCenter, qui règle la boucle fermée de Loop (Face ID avant tout choix qui fait envoyer).

/// Mode affiché et choisi, tenu à jour quand il change ailleurs.
public final class LoopModeModel: ObservableObject {
    @Published public private(set) var mode: LoopMode
    private let store: LoopModeStore
    private var observer: NSObjectProtocol?

    public init(store: LoopModeStore = LoopModeStore()) {
        self.store = store
        self.mode = store.mode
        observer = NotificationCenter.default.addObserver(forName: LoopModeStore.didChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            guard let self else { return }
            self.mode = self.store.mode
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func choose(_ mode: LoopMode) {
        store.set(mode)
        self.mode = store.mode
    }
}

extension LoopModeTint {
    public var color: Color {
        switch self {
        case .blue: return .blue
        case .orange: return .orange
        case .purple: return .purple
        }
    }
}

// MARK: - Bandeau de l'écran principal

public struct LoopModeBannerView: View {
    private let banner: LoopModeBanner
    private let busy: Bool
    private let onModeTapped: () -> Void
    private let onCutButton: () -> Void
    private let onCancelDeclaration: () -> Void
    /// « Faire un bolus », sous « Couper la basale » : renvoie vers l'écran Bolus de Loop (nil : pas de bouton).
    private let onBolus: (() -> Void)?
    /// Ligne « Piloté par … » (ou pompe sur le PDM) touchée : renvoie vers le seul écran où cela se change.
    private let onPilotTapped: (() -> Void)?
    /// « Je mange », sous « Faire un bolus » : ouvre l'écran « Je mange » (nil : pas de bouton).
    private let onAnnouncedMeal: (() -> Void)?
    /// « Revenir en fermée » (boucle ouverte d'office par la garde capteur) : nil, pas de bouton.
    private let onResumeLoop: (() -> Void)?
    /// Basale en cours et dernier bolus, d'un coup d'œil (nil : pas affiché).
    private let insulinStatus: InsulinStatus?

    public init(banner: LoopModeBanner, busy: Bool = false, insulinStatus: InsulinStatus? = nil,
                onModeTapped: @escaping () -> Void = {},
                onCutButton: @escaping () -> Void, onCancelDeclaration: @escaping () -> Void = {},
                onBolus: (() -> Void)? = nil, onPilotTapped: (() -> Void)? = nil,
                onAnnouncedMeal: (() -> Void)? = nil, onResumeLoop: (() -> Void)? = nil) {
        self.onResumeLoop = onResumeLoop
        self.onBolus = onBolus
        self.onPilotTapped = onPilotTapped
        self.onAnnouncedMeal = onAnnouncedMeal
        self.banner = banner
        self.insulinStatus = insulinStatus
        self.busy = busy
        self.onModeTapped = onModeTapped
        self.onCutButton = onCutButton
        self.onCancelDeclaration = onCancelDeclaration
    }

    /// « Je mange », juste sous « Faire un bolus » : absent tant que le bandeau n'a pas de action à lui donner.
    @ViewBuilder
    private var announcedMealButton: some View {
        if let onAnnouncedMeal {
            Button(action: onAnnouncedMeal) {
                Label("Je mange", systemImage: "fork.knife")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .controlSize(.large)
            .accessibilityIdentifier("announcedMealButton")
        }
    }

    public var body: some View {
        let color = banner.tint.color
        VStack(spacing: 6) {
            // Coupure de basale : au-dessus du cadre du mode, pleine largeur.
            HStack(spacing: 8) {
                Button(action: onCutButton) {
                    Label(banner.cutButton, systemImage: banner.cutActive ? "play.circle" : "pause.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(banner.cutActive ? .green : .red)
                // Déclaration faite par erreur, dans les 10 min : retirée.
                if let cancel = banner.cancelButton {
                    Button(cancel, action: onCancelDeclaration)
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
            }
            .disabled(busy)
            if let onResumeLoop, let resume = banner.resumeButton {
                Button(action: onResumeLoop) {
                    Label(resume, systemImage: "arrow.uturn.backward.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }
            if let onBolus {
                Button(action: onBolus) {
                    Label("Faire un bolus", systemImage: "syringe")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }
            announcedMealButton
            if let insulinStatus {
                // Toujours sur deux lignes : dans la cellule de Loop (UIHostingConfiguration), un ViewThatFits
                // mesurait une hauteur énorme et n'affichait que les icônes.
                VStack(alignment: .leading, spacing: 2) { statusLabels(insulinStatus) }
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 3) {
                // Le nom du mode se touche pour en changer (choix puis confirmation).
                Button(action: onModeTapped) {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 10, height: 10)
                        Text(banner.title).font(.subheadline.weight(.bold)).foregroundStyle(color)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(color)
                        if let badge = banner.badge {
                            Text(badge.uppercased())
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(color)
                                .background(color.opacity(0.18), in: Capsule())
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityHint("Touche pour changer de mode de boucle")
                ForEach(banner.lines, id: \.self) { line in
                    if let onPilotTapped, LoopModeBanner.isPilotLine(line) {
                        // Qui pilote la pompe : se touche pour en changer (redirection vers Mode de boucle).
                        Button(action: onPilotTapped) {
                            HStack(spacing: 4) {
                                Text(line).font(.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(color)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Touche pour changer qui pilote la pompe")
                    } else {
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(line.hasPrefix("Basale coupée") ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(banner.accessibilityText)
            .padding(10)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.5), lineWidth: 1))
        }
    }

    @ViewBuilder
    private func statusLabels(_ status: InsulinStatus) -> some View {
        Label(status.basal, systemImage: "waveform.path")
            .foregroundStyle(status.basal.hasPrefix("Basale coupée") ? Color.red : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
        Label(status.lastBolus, systemImage: "syringe")
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Durée de la coupure

/// Choix de la durée de coupure : de 15 min en 15 min jusqu'à 4 h, ou jusqu'à reprise.
public struct BasalCutDurationPicker: View {
    private let title: String
    private let message: String
    private let onChoose: (BasalCutDuration) -> Void
    private let onCancel: () -> Void
    @State private var minutes = 30
    @State private var untilResume = false

    public init(title: String, message: String, onChoose: @escaping (BasalCutDuration) -> Void,
                onCancel: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.onChoose = onChoose
        self.onCancel = onCancel
    }

    private var duration: BasalCutDuration { untilResume ? .untilResume : .minutes(minutes) }

    public var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Stepper(value: $minutes, in: BasalCutDuration.stepMinutes...BasalCutDuration.maximumMinutes,
                    step: BasalCutDuration.stepMinutes) {
                Text(BasalCutDuration.minutes(minutes).label)
                    .font(.title2.weight(.semibold).monospacedDigit())
            }
            .disabled(untilResume)
            .opacity(untilResume ? 0.4 : 1)
            Toggle("Jusqu'à reprise", isOn: $untilResume)
            HStack(spacing: 12) {
                Button(action: onCancel) {
                    Text("Annuler").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { onChoose(duration) } label: {
                    Text("Couper " + (untilResume ? "jusqu'à reprise" : duration.label)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
    }
}

// MARK: - Choix du mode (réglages de Loop)

/// Ligne des réglages : « Mode de boucle » et le mode en vigueur, dans sa couleur.
public struct LoopModeSettingsRow: View {
    @ObservedObject private var model: LoopModeModel

    public init(model: LoopModeModel) {
        self.model = model
    }

    public var body: some View {
        HStack {
            Text("Mode de boucle")
            Spacer()
            Text(model.mode.title).foregroundStyle(model.mode.tint.color)
        }
    }
}

public struct LoopModeSettingsView: View {
    @ObservedObject private var model: LoopModeModel
    /// Relu à chaque affichage : il change avec le choix du pilote de la pompe.
    private let isPumpSimulated: () -> Bool
    /// Relu à chaque affichage : dépend du pilote et de l'algorithme choisis.
    private let isAutomaticDeliveryAllowed: () -> Bool
    @State private var pending: LoopMode?
    @State private var pilot = PumpPilotStore().pilot
    @State private var pendingPilot: PumpPilot?
    @State private var algorithm = AutomaticAlgorithmStore().algorithm
    @State private var detectorChoice = MealDetectorChoiceStore().choice
    @State private var calibration = MealCalibrationRead.read()
    private var detectorSettings: MealDetectorSettings { calibration.settings }
    @State private var authenticationError: String?

    public init(model: LoopModeModel, pumpSimulated: @escaping () -> Bool,
                automaticDeliveryAllowed: @escaping () -> Bool) {
        self.model = model
        self.isPumpSimulated = pumpSimulated
        self.isAutomaticDeliveryAllowed = automaticDeliveryAllowed
    }

    private var pumpSimulated: Bool {
        _ = pilot
        return isPumpSimulated()
    }

    private var automaticDeliveryAllowed: Bool {
        _ = pilot
        _ = algorithm
        return isAutomaticDeliveryAllowed()
    }

    /// Face ID (ou code de l'iPhone) avant tout choix qui fait envoyer de l'insuline automatiquement.
    private func authenticate(_ reason: String, then action: @escaping () -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authenticationError = "Face ID ou code de l'iPhone indisponible : choix refusé."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                if ok { action() } else { authenticationError = "Identification refusée : rien n'a changé." }
            }
        }
    }

    /// Détection des repas (05/12/2026) : quel détecteur confirme la montée d'un repas dans la décision. Toujours
    /// derrière Face ID ; la référence par défaut ; les détecteurs CUSUM ne comptent qu'avec des réglages validés.
    private var mealDetectorSection: some View {
        let readiness = { (choice: MealDetectorChoice) in MealDetectorObserver.shared.readiness(for: choice.rawValue) }
        // V106, lot S : le titre nomme le détecteur qui confirme réellement la montée, pas seulement le choix
        // enregistré, et la dernière ligne dit ce qu'il manque pour que le choix soit mis en service.
        let service = MealDetectorService(choice: detectorChoice, calibration: calibration)
        return Section {
            VStack(alignment: .leading, spacing: 5) {
                Text("Détecteur en service").font(.headline)
                Text(service.inService.label)
                Text(calibration.label).font(.subheadline)
                Text(detectorChoice.confirmationDescription(settings: detectorSettings))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let step = service.nextStep {
                    Text(step).font(.subheadline)
                }
            }
            // V106 : comparaison mesurée par le banc, lue dans le fichier calibré, à lire avant de valider.
            MealDetectorComparisonLines(lines: detectorSettings.comparison?.lines(for: detectorChoice) ?? [])
            MealDetectorLastCycle()
            ForEach(MealDetectorChoice.allCases, id: \.self) { candidate in
                Button {
                    guard candidate != detectorChoice else { return }
                    authenticate("Changer le détecteur de repas de la décision") {
                        do { try MealDetectorChoiceStore().set(candidate) }
                        catch { authenticationError = "Le choix du détecteur n’a pas pu être enregistré." }
                        detectorChoice = MealDetectorChoiceStore().choice
                    }
                } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.label).foregroundStyle(.primary)
                            if candidate != .reference {
                                let unmet = readiness(candidate).unmet
                                Text(unmet.isEmpty ? "Conditions conseillées remplies (repas saisis à vérifier dans le rapport)."
                                     : "Conseillé avant de le choisir : " + unmet.joined(separator: ", ") + ".")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if candidate == detectorChoice {
                            Image(systemName: "checkmark").accessibilityLabel("Détecteur sélectionné")
                        }
                    }
                }
            }
            if let previous = MealDetectorChoiceStore().previous, previous != detectorChoice {
                Button("Revenir à : \(previous.label)") {
                    authenticate("Revenir au détecteur de repas précédent") {
                        do { try MealDetectorChoiceStore().set(previous) }
                        catch { authenticationError = "Le choix précédent n’a pas pu être restauré." }
                        detectorChoice = MealDetectorChoiceStore().choice
                    }
                }
            }
            if detectorSettings.calibratedAt != nil && !detectorSettings.validated {
                Button("Valider les réglages calibrés du détecteur") {
                    authenticate("Valider les réglages calibrés du détecteur de repas") {
                        let current = MealCalibrationRead.read()
                        guard current == calibration, current.settings.calibratedAt != nil else {
                            calibration = current
                            authenticationError = "Le calibrage a changé. Vérifie la version affichée."
                            return
                        }
                        var s = current.settings
                        s.validated = true
                        do { try s.save() }
                        catch { authenticationError = "La validation n’a pas pu être enregistrée." }
                        calibration = MealCalibrationRead.read()
                    }
                }
            }
        } header: {
            Text("Détection des repas")
        } footer: {
            Text("La coche indique le choix enregistré. La dernière boucle montre le signal effectivement consulté à cette heure.")
        }
    }

    /// Coupure de basale commandée à la pompe par Loop, pas encore reprise : le passage au PDM attend la reprise.
    private var pumpCutInProgress: Bool { BasalCutStore().current?.kind.commandsPump == true }

    public var body: some View {
        List {
            Section {
                Picker(LoopModeTexts.pumpCommandedByLabel, selection: Binding(get: { pilot }, set: { if $0 != pilot { pendingPilot = $0 } })) {
                    ForEach(PumpPilot.allCases) { Text($0.title).tag($0) }
                }
                .confirmationDialog(pendingPilot == .loop ? "La pompe est-elle appairée à Loop ?" : "Le PDM pilote la pompe ?",
                                    isPresented: Binding(get: { pendingPilot != nil }, set: { if !$0 { pendingPilot = nil } }),
                                    titleVisibility: .visible) {
                    if let pendingPilot, !(pendingPilot == .pdm && pumpCutInProgress) {
                        Button(pendingPilot == .loop ? "Oui, Loop pilote la pompe" : "Oui, le PDM pilote") {
                            let apply = {
                                PumpPilotStore().set(pendingPilot)
                                pilot = pendingPilot
                            }
                            self.pendingPilot = nil
                            // Loop en semi-fermée ou fermée : le choix fait partir l'envoi automatique.
                            // Jugé sur le mode CHOISI : pendant une panne de capteur, le mode en vigueur est « ouverte » mais le
                            // mode choisi revient dès que le capteur est rétabli.
                            let chosen = LoopModeStore().chosenMode
                            if pendingPilot == .loop && chosen != .open {
                                authenticate("Loop va piloter la pompe en \(chosen.title.lowercased())", then: apply)
                            } else {
                                apply()
                            }
                        }
                    }
                    Button("Annuler", role: .cancel) { pendingPilot = nil }
                } message: {
                    Text(pendingPilot == .loop
                         ? (model.mode == .open
                            ? "Loop enverra à la pompe les bolus que tu valides. Ne choisis Loop que si la pompe est appairée à Loop et plus au PDM."
                            : "Loop enverra à la pompe les bolus que tu valides et, en \(model.mode.title.lowercased()), de l'insuline automatiquement (\(algorithm.title.lowercased())). Ne choisis Loop que si la pompe est appairée à Loop et plus au PDM. Confirmation par Face ID.")
                         : pumpCutInProgress
                         ? "Une coupure de basale envoyée par Loop à la pompe est en cours : reprends d'abord la basale depuis Loop, sinon Loop compterait la pompe arrêtée sans fin."
                         : "Loop n'enverra plus rien à la pompe. Les bolus saisis dans Loop seront notés comme faits au PDM.")
                }
            } header: {
                Text("Pompe")
            } footer: {
                Text(pilot.summary)
            }

            // Toujours visible, même pompe sur le PDM : l'algorithme se choisit avant l'appairage, pour qu'il pilote
            // dès que Loop prend la main.
            do {
                Section {
                    ForEach(AutomaticAlgorithm.allCases) { candidate in
                        Button {
                            guard candidate.isAvailable, candidate != algorithm else { return }
                            let apply = {
                                AutomaticAlgorithmStore().set(candidate)
                                algorithm = AutomaticAlgorithmStore().algorithm
                            }
                            // Semi-fermée ou fermée : le nouvel algorithme pilote aussitôt la pompe.
                            if LoopModeStore().chosenMode != .open && pilot == .loop {
                                authenticate("Changer l'algorithme qui pilote la pompe", then: apply)
                            } else {
                                apply()
                            }
                        } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(candidate.title)
                                            .foregroundStyle(candidate.isAvailable ? .primary : .secondary)
                                        if !candidate.isAvailable {
                                            Text("BIENTÔT").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(candidate.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if candidate == algorithm {
                                    Image(systemName: "checkmark").accessibilityLabel("Algorithme en vigueur")
                                }
                            }
                        }
                        .disabled(!candidate.isAvailable)
                    }
                } header: {
                    Text("Algorithme en semi-fermée et fermée")
                } footer: {
                    if pilot != .loop {
                        Text("La pompe est sur le PDM : l'algorithme choisi pilotera dès que Loop prendra la main (appairage du patch).")
                    }
                }
            }

            mealDetectorSection
                .onAppear {
                    detectorChoice = MealDetectorChoiceStore().choice
                    calibration = MealCalibrationRead.read()
                }

            AnnouncedMealSettingsSection()

            PumpCheckSettingsSection()

            SplitBolusSection()

            Section {
                ForEach(LoopMode.allCases) { mode in
                    Button {
                        if mode != model.mode { pending = mode }
                    } label: {
                        HStack(alignment: .top) {
                            Circle().fill(mode.tint.color).frame(width: 12, height: 12).padding(.top, 4)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(mode.title).foregroundStyle(.primary)
                                    if LoopModePolicy.isSimulation(mode, pumpSimulated: pumpSimulated,
                                                                   automaticDeliveryAllowed: automaticDeliveryAllowed) {
                                        Text("SIMULATION").font(.caption2.weight(.heavy)).foregroundStyle(mode.tint.color)
                                    }
                                }
                                Text(mode.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if mode == model.mode {
                                Image(systemName: "checkmark").foregroundStyle(mode.tint.color)
                                    .accessibilityLabel("Mode en vigueur")
                            }
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !pumpSimulated && automaticDeliveryAllowed {
                        Text("Semi-fermée et Fermée : Loop envoie lui-même l'insuline à la pompe (\(algorithm.title.lowercased())). Le fantôme continue de simuler à côté, dans son onglet.")
                    } else {
                        Text("Semi-fermée et Fermée sont des simulations : l'algorithme joue dans l'onglet Fantôme, aucune insuline n'est envoyée par Loop.")
                    }
                    if pumpSimulated {
                        Text("Pompe simulée : le PDM pilote la vraie pompe.")
                    }
                }
            }
        }
        .navigationTitle("Mode de boucle")
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(get: { pending != nil },
                                                                             set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            if let pending, let confirmation {
                Button(confirmation.button) {
                    self.pending = nil
                    if LoopModePolicy.deliversAutomatically(pending, pumpSimulated: pumpSimulated,
                                                            automaticDeliveryAllowed: automaticDeliveryAllowed) {
                        authenticate("Loop va envoyer de l'insuline automatiquement") { model.choose(pending) }
                    } else {
                        model.choose(pending)
                    }
                }
            }
            Button("Annuler", role: .cancel) { pending = nil }
        } message: {
            Text(confirmation?.message ?? "")
        }
        .alert(authenticationError ?? "", isPresented: Binding(get: { authenticationError != nil },
                                                                 set: { if !$0 { authenticationError = nil } })) {
            Button("OK", role: .cancel) { authenticationError = nil }
        }
    }

    private var confirmation: (title: String, message: String, button: String)? {
        pending.map { LoopModePolicy.confirmation(to: $0, pumpSimulated: pumpSimulated,
                                                  automaticDeliveryAllowed: automaticDeliveryAllowed) }
    }
}

/// Réglages de « Je mange » : taille et part par type, par pas de 5 % (taille ×0,05). Modifiables seulement après
/// Face ID, comme la section « Détection des repas ». Rien ici n'envoie d'insuline.
public struct AnnouncedMealSettingsSection: View {
    @State private var settings = AnnouncedMealSettingsStore().settings
    @State private var authenticationError: String?

    public init() {}

    /// Face ID (ou code de l'iPhone) avant tout changement de réglage.
    private func authenticate(_ reason: String, then action: @escaping () -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authenticationError = "Face ID ou code de l'iPhone indisponible : réglage refusé."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                if ok { action() } else { authenticationError = "Identification refusée : rien n'a changé." }
            }
        }
    }

    private func change(_ type: AnnouncedMealType, size sizeDelta: Double = 0, share shareDelta: Double = 0) {
        authenticate("Modifier les réglages de « Je mange »") {
            var new = settings
            new.size[type] = ((new.size[type] ?? 1) + sizeDelta).rounded(toPlaces: 2)
            new.share[type] = ((new.share[type] ?? 0.5) + shareDelta).rounded(toPlaces: 2)
            let store = AnnouncedMealSettingsStore()
            try? store.set(new)
            settings = store.settings
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded())) %" }

    private func factor(_ value: Double) -> String {
        "×" + String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    }

    public var body: some View {
        Section {
            ForEach(AnnouncedMealType.allCases, id: \.self) { type in
                VStack(alignment: .leading, spacing: 6) {
                    Text(type.label).font(.headline)
                    Text(type.explanation).font(.caption).foregroundStyle(.secondary)
                    if !(type == .apero || type == .gouter) {
                        Stepper("Taille : \(factor(settings.size[type] ?? 1))",
                                onIncrement: { change(type, size: 0.05) },
                                onDecrement: { change(type, size: -0.05) })
                    }
                    Stepper((type == .apero || type == .gouter ? "Part de l'en-cas : " : "Dose de départ : ")
                            + percent(settings.share[type] ?? 0.5),
                            onIncrement: { change(type, share: 0.05) },
                            onDecrement: { change(type, share: -0.05) })
                    // Effet réel (taille × part) : le grignotage par défaut donne 15 % d'un repas habituel, pas 60 %.
                    if let effect = settings.firstShareOfUsualMeal(type) {
                        Text("Soit \(percent(effect)) d'un repas habituel au départ.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            if let authenticationError {
                Text(authenticationError).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Je mange")
        } footer: {
            Text("La taille multiplie les glucides de ton habitude. Le premier geste passe toujours par l'écran Bolus "
                 + "(Face ID), la suite par l'envoi automatique. Plafonds et verrous restent ceux d'aujourd'hui.")
        }
    }
}

private extension Double {
    /// Évite la dérive des pas de 0,05 cumulés.
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}


/// Comparaison du détecteur choisi avec la détection actuelle, mesurée par le banc et lue dans le fichier de
/// réglages calibrés (V106). Vue à part, pour ne pas alourdir le corps de la section. Aucune ligne : rien d'affiché.
private struct MealDetectorComparisonLines: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(lines[index])
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct MealDetectorLastCycle: View {
    @State private var cycle = MealDetectorDiagnostics.last
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Dernière boucle du moteur de repas").font(.headline)
            if let cycle {
                Text(cycle.date.formatted(date: .numeric, time: .standard) +
                     (cycle.live ? " · Mode réel" : " · Simulation"))
                Text(cycle.origin).fontWeight(.semibold)
                Text(cycle.route)
                Text(cycle.observation)
                Text(cycle.schedule).foregroundStyle(.secondary)
                Text("Une confirmation de montée ne prouve aucun envoi d’insuline.").foregroundStyle(.secondary)
            } else {
                Text("Aucune boucle observée depuis l’ouverture de l’application.")
            }
        }
        .font(.subheadline)
        .onAppear { cycle = MealDetectorDiagnostics.last }
        .onReceive(NotificationCenter.default.publisher(for: MealDetectorDiagnostics.didChange)) { _ in
            cycle = MealDetectorDiagnostics.last
        }
    }
}
