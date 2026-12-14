import Charts
import SwiftUI

/// Une alerte en ligne colorée.
struct AlertRow: View {
    let alert: ForecastAlert

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: alert.isLow ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title).font(.subheadline.bold())
                Text(alert.message).font(.caption)
            }
        }
        .foregroundStyle(alert.isLow ? Theme.danger : Theme.warning)
        .listRowBackground(alert.isLow ? Theme.dangerSoft : Theme.warningSoft)
    }
}

/// Bandeau d'alerte affiché au-dessus de tous les onglets ; il vibre à chaque nouvelle alerte.
struct AlertBanner: View {
    @Environment(AlertMonitor.self) private var monitor

    /// Avance chaque minute tant qu'une alerte est affichée : une alerte après repas trop ancienne
    /// disparaît même sans nouvelle vérification.
    @State private var tick = Date.now

    var body: some View {
        let _ = tick
        let alerts = monitor.displayed(at: .now)
        if let alert = alerts.first {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    monitor.presented = alert
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: alert.kind == .pumpFailure ? "cross.case.fill" : alert.isLow ? "exclamationmark.triangle.fill" : "arrow.up.right.circle.fill")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(alert.title).font(.headline)
                            Text(alert.message).font(.subheadline)
                                .multilineTextAlignment(.leading)
                            Text(alerts.count > 1 ? "Touche pour le détail · + \(alerts.count - 1) autre alerte" : "Touche pour le détail et l'analyse")
                                .font(.caption.bold())
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Ouvre les causes possibles et la conduite à tenir")
                Button {
                    monitor.dismiss()
                } label: {
                    Image(systemName: "xmark").font(.footnote.bold()).padding(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Masquer l'alerte")
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(alert.isLow || alert.kind == .pumpFailure ? Color(UIColor(hex: 0xC62828)) : Color(UIColor(hex: 0xC56A00)),
                        in: RoundedRectangle(cornerRadius: 18))
            .shadow(radius: 8, y: 4)
            .padding(.horizontal, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { tick = $0 }
        }
    }
}

/// Détail d'une alerte : conduite à tenir et causes possibles (sans IA), puis Claude sur demande.
struct AlertDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let alert: ForecastAlert
    @State private var showingMeal: Meal?

    var body: some View {
        let settings = store.settings
        let meal = alert.mealID.flatMap { id in store.meals.first { $0.id == id } }
        let color = alert.isLow || alert.kind == .pumpFailure ? Theme.danger : Theme.warning
        NavigationStack {
            List {
                Section {
                    AlertRow(alert: alert)
                }

                if !alert.steps.isEmpty {
                    Section {
                        ForEach(Array(alert.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(index + 1)")
                                    .font(.headline)
                                    .foregroundStyle(color)
                                    .frame(width: 20)
                                Text(step)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } header: {
                        Text("À faire maintenant")
                    } footer: {
                        Text("Suis d'abord le protocole écrit de ton équipe médicale s'il dit autre chose.")
                    }
                }

                if !alert.causes.isEmpty {
                    Section {
                        ForEach(alert.causes, id: \.self) { cause in
                            Label {
                                Text(cause)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "questionmark.circle").foregroundStyle(color)
                            }
                        }
                    } header: {
                        Text("Causes possibles")
                    } footer: {
                        Text("Calculé sur l'iPhone, sans IA, de la plus probable à la moins probable.")
                    }
                }

                if let meal, let analysis = MealAnalysis.make(for: store.insulinMeal(meal), meals: store.insulinMeals, readings: store.glucoseReadings, settings: settings) {
                    CoachSection(analysis: analysis, alert: alert)
                    Section {
                        Button {
                            showingMeal = meal
                        } label: {
                            Label("Voir l'analyse du repas de \(meal.date.formatted(date: .omitted, time: .shortened))", systemImage: "chart.xyaxis.line")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        AnalysisActionsView { AnalysisBuilder.make(alert: alert, store: store) }
                    } label: {
                        Label("Analyser les 6 dernières heures avec une IA", systemImage: "square.and.arrow.up.on.square")
                    }
                } footer: {
                    Text("Demande à Claude avec ta clé, ou exporte l'alerte, ta courbe, tes repas et tes bolus pour ChatGPT ou une autre IA.")
                }
            }
            .themedList()
            .navigationTitle("Alerte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
            .sheet(item: $showingMeal) { MealAnalysisView(meal: $0) }
        }
    }
}
