// Carte de l’heure du repas (sorti de MealView.swift).
import SwiftUI
import UserNotifications

/// Carte de l'heure du repas (v98) : « Déjeuner : X U d'après tes habitudes », « Moins », « Valider », « Plus ».
/// Reste tant que la proposition est valable. Tout envoi passe par Loop (verrous, Face ID).
struct HabitualMealCardSection: View {
    @Environment(\.loopBridge) private var loop
    @Environment(AppNavigation.self) private var navigation
    @State private var message: String?

    let card: HabitualMealCardInfo

    var body: some View {
        if let loop {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(card.text, systemImage: "fork.knife.circle.fill").font(.headline)
                        if let surplus = card.surplus { Text(surplus).font(.footnote).foregroundStyle(.orange) }
                        if let message { Text(message).font(.footnote).foregroundStyle(.red) }
                        HStack(spacing: 8) {
                            Button { change(loop, more: false) } label: {
                                Text("Moins").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            Button { navigation.tab = .loop; loop.validateHabitualMeal() } label: {
                                Text("Valider").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            Button { change(loop, more: true) } label: {
                                Text("Plus").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
        }
    }

    private func change(_ loop: any GlucoprotLoopBridge, more: Bool) {
        loop.rescaleHabitualMeal(more: more) { text in DispatchQueue.main.async { message = text } }
    }
}
