#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

// « Envoyer le reste » d'un repas automatique (validé en conception) : carte du repas en cours dans
// l'écran Loop, et fenêtre de choix (taille du repas ou glucides estimés).

/// Carte du repas automatique en cours (ou arrêté depuis moins de 3 h) dans l'écran principal de Loop.
public struct AutoMealCard: View {
    let context: AutoMealRemainderContext
    let active: Bool
    let onSendRemainder: () -> Void
    /// Repas annoncé par « Je mange » encore annulable : bouton « Je ne mange pas » (glucides retirés). nil : pas de bouton.
    let onNotEaten: (() -> Void)?
    /// Repas déjà saisi (L3-T6) ; nil : pas encore saisi.
    let entry: AutoMealEntry?
    /// Instant de lecture de `entry`, point de départ du décompte.
    private let shownAt = Date()

    public init(context: AutoMealRemainderContext, active: Bool, onSendRemainder: @escaping () -> Void,
                onNotEaten: (() -> Void)? = nil, entry: AutoMealEntry? = nil) {
        self.entry = entry
        self.context = context
        self.active = active
        self.onSendRemainder = onSendRemainder
        self.onNotEaten = onNotEaten
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(context.moment.frenchLabel) : repas automatique\(active ? " en cours" : "")", systemImage: "fork.knife")
                .font(.headline)
            if let entry {
                Text(AutoMealCardText.title(entry)).font(.subheadline)
                Text(AutoMealCardText.firstPart(entry)).font(.caption).foregroundStyle(.secondary)
                if case .waiting(_, .some) = entry.remainder {
                    // Décompte vivant : la carte n'est redessinée par Loop qu'à certains moments.
                    TimelineView(.periodic(from: shownAt, by: 1)) { timeline in
                        Text(AutoMealCardText.status(AutoMealCardText.ticking(
                            entry.remainder, elapsed: timeline.date.timeIntervalSince(shownAt)), waitReason: entry.waitReason) ?? "")
                            .font(.caption).monospacedDigit()
                    }
                } else if let status = AutoMealCardText.status(entry.remainder, waitReason: entry.waitReason) {
                    Text(status).font(.caption)
                }
            } else {
                Text("\(LoopActions.number(context.sentUnits)) U envoyés sur \(LoopActions.number(context.estimatedUnits)) U prévus.")
                    .font(.subheadline)
                Text("Repas pas encore saisi ? Envoie le reste en estimant la taille du repas. Tu pourras corriger ensuite en saisissant le repas ou en le prenant en photo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(action: onSendRemainder) {
                Label("Envoyer le reste", systemImage: "paperplane.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(entry.map { !AutoMealCardText.canSendRemainder($0.remainder) } ?? false)
            if let onNotEaten {
                Button(role: .destructive, action: onNotEaten) {
                    Label("Je ne mange pas", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.12)))
    }
}

/// Choix de la taille du repas (ou des glucides estimés), dose calculée, puis envoi.
public struct AutoMealRemainderSheet: View {
    let context: AutoMealRemainderContext
    let onSend: (_ size: AutoMealSize, _ carbs: Double?, _ units: Double) -> Void
    let onCancel: () -> Void
    @State private var size = AutoMealSize.usual
    @State private var carbsText = ""

    public init(context: AutoMealRemainderContext,
                onSend: @escaping (_ size: AutoMealSize, _ carbs: Double?, _ units: Double) -> Void,
                onCancel: @escaping () -> Void) {
        self.context = context
        self.onSend = onSend
        self.onCancel = onCancel
    }

    private var carbs: Double? {
        Double(carbsText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
            .flatMap { $0 > 0 && $0 < 400 ? $0 : nil }
    }

    private var remainder: AutoMealRemainder { AutoMealRemainder.make(context, size: size, carbs: carbs) }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Taille du repas", selection: $size) {
                        ForEach(AutoMealSize.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(carbs != nil)
                    HStack {
                        Text("Glucides estimés (facultatif)")
                        Spacer()
                        TextField("g", text: $carbsText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                    }
                } header: {
                    Text("Par rapport à ton \(context.moment.frenchLabel.lowercased()) habituel")
                } footer: {
                    Text(carbs == nil
                         ? "Plus petit : 70 % de la dose habituelle ; plus gros : 130 %."
                         : "Dose du repas calculée avec les glucides : \(LoopActions.number(remainder.mealUnits)) U.")
                }
                Section {
                    HStack {
                        Text("Reste à envoyer")
                        Spacer()
                        Text("\(LoopActions.number(remainder.units)) U").font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    Text(remainder.explanation).font(.caption).foregroundStyle(.secondary)
                } footer: {
                    Text("Le plus petit des deux est envoyé. Les verrous de sécurité sont vérifiés avant l'envoi. Ensuite, Loop n'envoie plus rien d'automatique pour ce repas. Si tu saisis le repas plus tard : plus gros, un complément est proposé ; plus petit, Loop te prévient.")
                }
                Section {
                    Button {
                        onSend(size, carbs, remainder.units)
                    } label: {
                        Text(remainder.units > 0 ? "Envoyer \(LoopActions.number(remainder.units)) U" : "Rien à envoyer")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(remainder.units <= 0)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Envoyer le reste")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler", action: onCancel) }
            }
        }
    }
}
#endif
