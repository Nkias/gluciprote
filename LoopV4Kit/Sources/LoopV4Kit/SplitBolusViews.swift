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

    public init() {}

    private var parsedUnits: Double? {
        Double(units.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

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
            Text("Une suite de bolus normaux envoyés par l'app. La basale continue et Loop garde tous ses moyens, mais il ne voit pas la part non envoyée : surveille la glycémie. Chaque envoi est revérifié : prévision sous 70 mg/dL ou inconnue, le reste est annulé. Un envoi qui ne peut pas partir (pompe injoignable, prévision pas à jour) est rattrapé sur le suivant, sans jamais dépasser le total.")
        }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            record = SplitBolusRunner.shared.record
        }
    }

    private func activeView(_ record: SplitBolusRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(record.plan.kind.titleLabel) en cours").font(.headline)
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
            TextField("Dose totale (U)", text: $units).disabled(authenticating)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
            if kind == .square {
                Stepper("Durée : \(Int(duration)) min", value: $duration, in: 60...180, step: 15).disabled(authenticating)
            }
            if let plan = preview {
                Text("\(plan.sends.count) envois de \(format(plan.sends[0].units)) U, un toutes les \(plan.intervalMinutes) min.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Lancer (Face ID)") { authenticate() }.disabled(preview == nil || authenticating)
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
                Stepper("Carré \(rule.minMinutes) à \(rule.maxMinutes) min : un envoi toutes les \(rule.intervalMinutes) min",
                        value: Binding(get: { settings.squareRules[i].intervalMinutes },
                                       set: { settings.squareRules[i].intervalMinutes = $0; SplitBolusRunner.shared.settings = settings }),
                        in: SplitBolusSettings.intervalRange)
            }
        }
    }

    private func authenticate() {
        guard let u = parsedUnits, !authenticating else { return }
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
                let started = SplitBolusRunner.shared.start(kind: frozenKind, totalUnits: u, durationMinutes: frozenDuration, now: Date())
                message = started == nil ? (SplitBolusRunner.shared.startRefusal ?? "Impossible de lancer.") : nil
                record = SplitBolusRunner.shared.record
                if started != nil { SplitBolusRunner.shared.onStart?() }
            }
        }
    }

    private func format(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }
}

// GLUCIPROTE: bandeau de l'écran principal pendant un plan actif : avancement et « Interrompre » (arrêter est sûr : pas de Face ID,
// une confirmation suffit). Appelle `SplitBolusRunner.shared.cancel`.
public struct SplitBolusBannerView: View {
    @State private var record = SplitBolusRunner.shared.record
    @State private var confirming = false
    @State private var confirmingAll = false

    public init() {}

    /// Confirmation de « Annuler tous les bolus ».
    static let cancelAllConfirmation = (title: "Annuler tous les bolus ?",
        message: "Le plan en cours, le reste de repas en attente et toute dose en attente ne seront pas envoyés. Un envoi déjà transmis à la pompe peut encore se terminer. La boucle n'est pas modifiée.")

    private func format(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }

    /// Phrase d'avancement : « Bolus carré en cours : X U envoyées sur Y U ».
    static func progressText(_ record: SplitBolusRecord) -> String {
        let sent = String(format: "%.2f", record.plan.sentUnits).replacingOccurrences(of: ".", with: ",")
        let total = String(format: "%.2f", record.plan.totalUnits).replacingOccurrences(of: ".", with: ",")
        return "\(record.plan.kind.titleLabel) en cours : \(sent) U envoyées sur \(total) U"
    }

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
            if let record, record.isActive {
                banner(record)
            }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            record = SplitBolusRunner.shared.record
        }
        .onAppear { if SplitBolusRunner.shared.takeCancelAllRequest() { confirmingAll = true } }
        .onReceive(NotificationCenter.default.publisher(for: SplitBolusRunner.cancelAllRequested)) { _ in
            record = SplitBolusRunner.shared.record
            if SplitBolusRunner.shared.takeCancelAllRequest() { confirmingAll = true }
        }
    }

    /// Alerte « pompe ne répond pas » : texte exact de l'utilisateur, bouton « Annuler tous les bolus » (confirmation, sans Face ID).
    private var pumpAlertBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SplitBolusRunner.pumpNotRespondingText).font(.subheadline.weight(.semibold))
            HStack {
                Button("Annuler tous les bolus", role: .destructive) { confirmingAll = true }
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
            Button("Annuler tous les bolus", role: .destructive) {
                SplitBolusRunner.shared.cancelEverything(now: Date())
                self.record = SplitBolusRunner.shared.record
            }
            Button("Ne pas annuler", role: .cancel) {}
        } message: {
            Text(Self.cancelAllConfirmation.message)
        }
    }

    private func banner(_ record: SplitBolusRecord) -> some View {
        let text = Self.confirmationText(record)
        return HStack {
            Text(Self.progressText(record)).font(.subheadline.weight(.semibold))
            Spacer()
            Button("Interrompre", role: .destructive) { confirming = true }
                .buttonStyle(.bordered)
        }
        .padding(12)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .alert(text.title, isPresented: $confirming) {
            Button("Interrompre", role: .destructive) {
                SplitBolusRunner.shared.cancel(now: Date())
                self.record = SplitBolusRunner.shared.record
            }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text(text.message)
        }
    }
}
