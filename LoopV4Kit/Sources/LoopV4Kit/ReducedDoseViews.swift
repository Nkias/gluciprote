import SwiftUI

// Carte « Dose réduite » du Dashboard (V104). « J'ai vérifié » ferme la carte et n'envoie rien.

public struct ReducedDoseCardView: View {
    @State private var cards: [ReducedDose]
    @State private var now = Date()
    private let store: ReducedDoseLedger?

    public init() {
        store = .shared
        _cards = State(initialValue: ReducedDoseLedger.shared.cards)
    }

    /// Cartes fictives fixes (banc de pile) : le magasin n'est pas lu.
    public init(preview: [ReducedDose]) {
        store = nil
        _cards = State(initialValue: preview)
    }

    private func reload() {
        guard let store else { return }
        cards = store.cards
        now = Date()
    }

    public var body: some View {
        VStack(spacing: 8) {
            ForEach(cards) { card($0) }
        }
        .onAppear { reload() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: ReducedDoseLedger.didChange).receive(on: DispatchQueue.main)) { _ in
            reload()
        }
    }

    private func card(_ dose: ReducedDose) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Dose réduite").font(.subheadline.weight(.semibold))
            Text(dose.requestedText()).font(.subheadline)
            Text(dose.alreadySentText()).font(.subheadline)
            Text(dose.remainingText).font(.subheadline)
            Text(dose.outcomeText(now: now)).font(.subheadline.weight(.semibold))
            // Style explicite : dans une liste, seul le bouton répond au toucher.
            Button("J'ai vérifié") {
                store?.dismiss(dose.id)
                reload()
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}
