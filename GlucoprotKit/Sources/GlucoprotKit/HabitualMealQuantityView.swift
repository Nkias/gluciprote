// V106 lot F : « Je mange, repas habituel ». La quantité de référence (moyenne des repas déclarés) est affichée et
// reste modifiable pour le repas du jour, sans être enregistrée comme nouvelle référence. Cet écran ne calcule et
// n'envoie aucune dose : la suite passe par l'écran Bolus de Loop.
import SwiftUI

public struct HabitualMealQuantityView: View {
    private let detail: String
    private let maximum: Double
    /// Quantité proposée à l'ouverture : on peut y revenir d'une touche.
    private let proposed: Double
    private let onConfirm: (Double) -> Void
    @State private var grams: Double
    /// Un seul « Continuer » : un double toucher n'ouvre pas deux fois l'écran Bolus.
    @State private var confirmed = false

    /// - Parameters:
    ///   - grams: quantité proposée, en g.
    ///   - detail: d'où vient cette quantité.
    ///   - maximum: quantité la plus haute acceptée, en g.
    ///   - onConfirm: quantité retenue pour le repas du jour.
    public init(grams: Double, detail: String, maximum: Double, onConfirm: @escaping (Double) -> Void) {
        self.detail = detail
        self.maximum = maximum
        self.onConfirm = onConfirm
        let start = Self.bounded(grams, maximum: maximum)
        proposed = start
        _grams = State(initialValue: start)
    }

    /// Quantité au gramme, entre 1 g et `maximum`. Illisible : 1 g, jamais une valeur inventée plus haute.
    static func bounded(_ grams: Double, maximum: Double) -> Double {
        guard grams.isFinite else { return 1 }
        let top = maximum.isFinite ? max(1, maximum.rounded(.down)) : 1
        return min(max(grams.rounded(), 1), top)
    }

    static func stepped(_ grams: Double, by delta: Double, maximum: Double) -> Double {
        bounded(grams + delta, maximum: maximum)
    }

    /// « 61 g ». Borné avant la conversion en entier : jamais de plantage sur une valeur démesurée.
    static func text(_ grams: Double) -> String { "\(Int(bounded(grams, maximum: 9_999))) g" }

    public var body: some View {
        Form {
            Section {
                Text(Self.text(grams))
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .frame(maxWidth: .infinity)
                HStack(spacing: 8) {
                    step("Moins 10 g", -10)
                    step("Moins 5 g", -5)
                    step("Moins 1 g", -1)
                }
                HStack(spacing: 8) {
                    step("Plus 1 g", 1)
                    step("Plus 5 g", 5)
                    step("Plus 10 g", 10)
                }
                if grams != proposed {
                    Button("Revenir à \(Self.text(proposed))") { grams = proposed }
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .buttonStyle(.borderless)
                }
            } header: {
                Text("Glucides de ce repas")
            } footer: {
                Text(detail + " La quantité que tu changes ici ne vaut que pour ce repas.")
            }
            Section {
                Button {
                    guard !confirmed else { return }
                    confirmed = true
                    onConfirm(grams)
                } label: {
                    Text("Continuer").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(confirmed)
            } footer: {
                Text("La dose se calcule ensuite sur l'écran Bolus, où tu la vérifies et la confirmes.")
            }
        }
        .navigationTitle("Repas habituel")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ title: String, _ delta: Double) -> some View {
        Button { grams = Self.stepped(grams, by: delta, maximum: maximum) } label: {
            Text(title).font(.footnote.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }
}
