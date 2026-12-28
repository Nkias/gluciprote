import SwiftUI
import LocalAuthentication

// Réglages et lancement du bolus duo ou carré (L12-T2). Face ID une fois, au départ ; un bolus manuel reste possible
// ensuite. Tout part du `SplitBolusRunner`, qui n'envoie que des bolus normaux.

public struct SplitBolusSection: View {
    @State private var kind: SplitBolusKind = .duo
    @State private var units = ""
    @State private var duration = 90.0
    @State private var settings = SplitBolusRunner.shared.settings
    @State private var record = SplitBolusRunner.shared.record
    @State private var message: String?
    @State private var authenticating = false

    /// Appelé avec le total du plan quand il est lancé (écran Bolus).
    private let onStarted: ((Double) -> Void)?

    /// La dose préremplie est celle que Loop recommande (rien n'était tapé dans l'écran Bolus).
    private let isRecommended: Bool

    /// (V104) L'écran Bolus a des glucides à enregistrer juste après le lancement.
    private let mealExpected: Bool

    /// - Parameter initialUnits: dose déjà tapée dans l'écran Bolus, sinon dose recommandée (`isRecommended`).
    public init(initialUnits: Double? = nil, isRecommended: Bool = false, mealExpected: Bool = false,
                onStarted: ((Double) -> Void)? = nil) {
        self.onStarted = onStarted
        self.mealExpected = mealExpected
        self.isRecommended = isRecommended && (initialUnits ?? 0) > 0
        if let initialUnits, initialUnits > 0 {
            _units = State(initialValue: String(format: "%.2f", initialUnits).replacingOccurrences(of: ".", with: ","))
        }
    }

    private var parsedUnits: Double? {
        Double(units.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// Lancement impossible avec cette dose : dit avant Face ID.
    private var refusal: String? { parsedUnits.flatMap { SplitBolusRunner.shared.refusal(totalUnits: $0) } }

    /// Plan prévu avec les valeurs saisies (aperçu, rien n'est envoyé).
    private var preview: SplitBolusPlan? {
        guard let u = parsedUnits else { return nil }
        let plan = SplitBolusPlan(kind: kind, totalUnits: u, durationMinutes: kind == .square ? Int(duration) : nil,
                                  start: Date(), settings: settings)
        return plan.sends.isEmpty ? nil : plan
    }

    public var body: some View {
        Section {
            if let record, record.isActive {
                activeView(record)
            } else {
                startView
            }
            if let note = record?.note { Text(note).font(.footnote).foregroundStyle(.orange) }
            if let message { Text(message).font(.footnote).foregroundStyle(.red) }
            settingsView
        } header: {
            Text("Bolus duo et carré")
        } footer: {
            Text("Une suite de bolus normaux envoyés par l'app. La basale continue et Loop garde tous ses moyens : il compte la part non envoyée dans sa prévision. Chaque envoi est revérifié : prévision sous 70 mg/dL, Loop te demande de valider avec Face ID ou le code, sinon le reste est annulé ; prévision inconnue, le reste est annulé. Un envoi qui ne peut pas partir (pompe injoignable, prévision pas à jour) est rattrapé sur le suivant, sans jamais dépasser le total.")
        }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            record = SplitBolusRunner.shared.record
        }
    }

    private func activeView(_ record: SplitBolusRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(record.plan.kind.titleLabel) \(record.validationAskedAt == nil ? "en cours" : "à valider")").font(.headline)
            let sent = record.plan.sends.filter { $0.status == .sent }.count
            let planned = record.plan.sends.filter { $0.status != .deferred }.count
            Text("\(sent) envoi(s) sur \(planned), \(format(record.committedUnits)) U restent à envoyer.")
                .font(.subheadline)
            Button("Annuler le reste", role: .destructive) {
                SplitBolusRunner.shared.cancel(now: Date())
                self.record = SplitBolusRunner.shared.record
            }
        }
    }

    private var startView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Type", selection: $kind) {
                Text("Duo").tag(SplitBolusKind.duo)
                Text("Carré").tag(SplitBolusKind.square)
            }.pickerStyle(.segmented).disabled(authenticating)
            HStack {
                Text("Dose totale")
                Spacer()
                TextField("0", text: $units).disabled(authenticating)
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .font(.title3.bold())
                    .frame(maxWidth: 90)
                Text("U").foregroundStyle(.secondary)
            }
            if isRecommended {
                Text("Dose recommandée par Loop, modifiable.").font(.footnote).foregroundStyle(.secondary)
            }
            if kind == .square {
                Stepper("Durée : \(Int(duration)) min", value: $duration, in: 45...180, step: 15).disabled(authenticating)
            }
            if let plan = preview {
                Text(plan.summary(timeZone: .current)).font(.footnote).foregroundStyle(.secondary)
            }
            if let refusal { Text(refusal).font(.footnote).foregroundStyle(.red) }
            Button("Lancer (Face ID)") { authenticate() }
                .buttonStyle(SplitBolusLaunchButtonStyle())
                .disabled(preview == nil || refusal != nil || authenticating)
                .padding(.top, 4)
        }
    }

    private var settingsView: some View {
        DisclosureGroup("Réglages") {
            Stepper("Duo : intervalle \(settings.duoIntervalMinutes) min",
                    value: Binding(get: { settings.duoIntervalMinutes },
                                   set: { settings.duoIntervalMinutes = $0; SplitBolusRunner.shared.settings = settings }),
                    in: SplitBolusSettings.intervalRange)
            ForEach(settings.squareRules.indices, id: \.self) { i in
                let rule = settings.squareRules[i]
                // La première règle couvre aussi les durées plus courtes (45 min, V104).
                let range = i == 0 ? "Carré jusqu'à \(rule.maxMinutes) min" : "Carré \(rule.minMinutes) à \(rule.maxMinutes) min"
                Stepper("\(range) : un envoi toutes les \(rule.intervalMinutes) min",
                        value: Binding(get: { settings.squareRules[i].intervalMinutes },
                                       set: { settings.squareRules[i].intervalMinutes = $0; SplitBolusRunner.shared.settings = settings }),
                        in: SplitBolusSettings.intervalRange)
            }
        }
    }

    private func authenticate() {
        guard let u = parsedUnits, !authenticating, refusal == nil else { return }
        message = nil   // le message d'un essai précédent ne reste pas affiché pendant le nouveau
        // Valeurs figées : le plan démarre avec exactement ce que la demande de Face ID annonce.
        let frozenKind = kind
        let frozenDuration: Int? = kind == .square ? Int(duration) : nil
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            message = "Face ID ou code de l'iPhone indisponible : rien n'est lancé."
            return
        }
        authenticating = true
        let reason = "Lancer un \(frozenKind.label) de \(format(u)) U"
            + (frozenDuration.map { " sur \($0) min" } ?? "")
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                authenticating = false
                guard ok else { message = "Identification refusée : rien n'est lancé."; return }
                let started = SplitBolusRunner.shared.start(kind: frozenKind, totalUnits: u, durationMinutes: frozenDuration, now: Date(),
                                                            asksValidation: true, mealExpected: mealExpected)
                message = started == nil ? (SplitBolusRunner.shared.startRefusal ?? "Impossible de lancer.") : nil
                record = SplitBolusRunner.shared.record
                if let started {
                    // L'écran d'abord : le plan est rattaché à son repas avant le premier envoi.
                    onStarted?(started.plan.totalUnits)
                    SplitBolusRunner.shared.onStart?()
                }
            }
        }
    }

    private func format(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }
}

/// Même aspect que le bouton « Administrer » de l'écran Bolus (`ActionButtonStyle` de LoopKitUI, absent de ce paquet).
private struct SplitBolusLaunchButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding()
            .background(isEnabled ? Color.accentColor : Color.gray.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

// GLUCIPROTE: carte de l'écran Loop et du Dashboard : avancement d'un plan, résultat pendant 4 h et « Interrompre » (arrêter est sûr : pas de Face ID,
// une confirmation suffit). Appelle `SplitBolusRunner.shared.cancel`.
/// Question posée avant d'arrêter des envois, montrée par l'écran qui porte la carte.
public struct SplitBolusConfirmation {
    public let title: String
    public let message: String
    public let confirmLabel: String
    public let cancelLabel: String
    public let action: () -> Void
}

public struct SplitBolusBannerView: View {
    @State private var record = SplitBolusRunner.shared.record
    @State private var confirming = false
    @State private var confirmingAll = false
    @State private var now = Date()
    /// Seul l'écran Loop répond à « Annuler tous les bolus » demandé depuis une notification.
    private let handlesCancelAllRequest: Bool

    /// Écran Loop : la carte est dans une cellule de tableau (`UIHostingConfiguration`), où `.alert` ne s'affiche jamais
    /// (« Interrompre » sans effet). Le contrôleur montre alors la question lui-même. nil : `.alert`.
    private let presentConfirmation: ((SplitBolusConfirmation) -> Void)?

    public init(handlesCancelAllRequest: Bool = true, presentConfirmation: ((SplitBolusConfirmation) -> Void)? = nil) {
        self.handlesCancelAllRequest = handlesCancelAllRequest
        self.presentConfirmation = presentConfirmation
    }

    private func interrupt() {
        SplitBolusRunner.shared.cancel(now: Date())
        record = SplitBolusRunner.shared.record
    }

    private func cancelAll() {
        SplitBolusRunner.shared.cancelEverything(now: Date())
        record = SplitBolusRunner.shared.record
    }

    private func askInterrupt(_ text: (title: String, message: String)) {
        guard let presentConfirmation else { confirming = true; return }
        presentConfirmation(SplitBolusConfirmation(title: text.title, message: text.message, confirmLabel: "Interrompre",
                                                   cancelLabel: "Continuer", action: interrupt))
    }

    private func askCancelAll() {
        guard let presentConfirmation else { confirmingAll = true; return }
        let text = Self.cancelAllConfirmation
        presentConfirmation(SplitBolusConfirmation(title: text.title, message: text.message, confirmLabel: "Annuler tous les bolus",
                                                   cancelLabel: "Ne pas annuler", action: cancelAll))
    }

    /// Confirmation de « Annuler tous les bolus ».
    static let cancelAllConfirmation = (title: "Annuler tous les bolus ?",
        message: "Le plan en cours, le reste de repas en attente et toute dose en attente ne seront pas envoyés. Un envoi déjà transmis à la pompe peut encore se terminer. La boucle n'est pas modifiée.")

    private func format(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }

    /// Phrase de confirmation : « Interrompre le bolus carré ? Les Z U restantes ne seront pas envoyées. »
    static func confirmationText(_ record: SplitBolusRecord) -> (title: String, message: String) {
        let left = String(format: "%.2f", record.committedUnits).replacingOccurrences(of: ".", with: ",")
        return ("Interrompre le \(record.plan.kind.label) ?",
                "Les \(left) U restantes ne seront pas envoyées. Un envoi déjà transmis à la pompe peut encore se terminer.")
    }

    public var body: some View {
        VStack(spacing: 8) {
            if record?.pumpNotResponding == true {
                pumpAlertBanner
            }
            if let record, let status = SplitBolusStatus(record: record, now: now) {
                card(record, status)
            }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            record = SplitBolusRunner.shared.record
            now = Date()
        }
        .onAppear { if handlesCancelAllRequest, SplitBolusRunner.shared.takeCancelAllRequest() { askCancelAll() } }
        .onReceive(NotificationCenter.default.publisher(for: SplitBolusRunner.cancelAllRequested)) { _ in
            record = SplitBolusRunner.shared.record
            if handlesCancelAllRequest, SplitBolusRunner.shared.takeCancelAllRequest() { askCancelAll() }
        }
    }

    /// Alerte « pompe ne répond pas » : texte exact de l'utilisateur, bouton « Annuler tous les bolus » (confirmation, sans Face ID).
    private var pumpAlertBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SplitBolusRunner.pumpNotRespondingText).font(.subheadline.weight(.semibold))
            HStack {
                Button("Annuler tous les bolus", role: .destructive) { askCancelAll() }
                    .buttonStyle(.borderedProminent)
                Button("Fermer") {
                    SplitBolusRunner.shared.dismissPumpAlert()
                    record = SplitBolusRunner.shared.record
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .alert(Self.cancelAllConfirmation.title, isPresented: $confirmingAll) {
            Button("Annuler tous les bolus", role: .destructive) { cancelAll() }
            Button("Ne pas annuler", role: .cancel) {}
        } message: {
            Text(Self.cancelAllConfirmation.message)
        }
    }

    /// Espace insécable avant « U » : le chiffre et son unité restent sur la même ligne.
    private static func unbroken(_ text: String) -> String { text.replacingOccurrences(of: " U", with: "\u{00A0}U") }

    private static func color(_ phase: SplitBolusStatus.Phase) -> Color {
        switch phase {
        case .active: return .orange
        case .done: return .green
        case .stopped: return .red
        }
    }

    private func card(_ record: SplitBolusRecord, _ status: SplitBolusStatus) -> some View {
        let text = Self.confirmationText(record)
        let color = Self.color(status.phase)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(Self.unbroken(status.title)).font(.subheadline.weight(.semibold))
                Spacer()
                if status.phase == .active {
                    Button("Interrompre", role: .destructive) { askInterrupt(text) }
                        .buttonStyle(.bordered)
                }
            }
            if status.phase != .done { ProgressView(value: status.progress).tint(color) }
            if let amounts = status.amounts {
                Text(Self.unbroken(amounts)).font(.subheadline).monospacedDigit()
                    .lineLimit(status.phase == .active ? 1 : nil).minimumScaleFactor(0.7)
            }
            if let next = status.next { Text(Self.unbroken(next)).font(.subheadline) }
            if let note = status.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            // (V104) Rouvre la fenêtre : c'est elle qui demande Face ID ou le code, ou annule.
            if status.needsValidation {
                Button("Valider ou annuler") { SplitBolusRunner.shared.reopenValidation() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .alert(text.title, isPresented: $confirming) {
            Button("Interrompre", role: .destructive) { interrupt() }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text(text.message)
        }
    }
}
