// Bloc « Objectifs » du Dashboard, dernier de la page. Les cibles viennent des réglages (`GoalProgress`), jamais d'un
// chiffre en dur. Jour : atteint ou pas encore ; autres périodes : « X j sur N » et la moyenne.
import SwiftUI

struct DashboardGoalsSection: View {
    @Environment(Store.self) private var store
    let period: DashboardPeriod
    let now: Date
    /// Avec Loop : glycémie et nutriments. Gluciprote seule : en plus sel et poids.
    var loopActive = true

    private static let dash = "—"

    private var goals: [GoalProgress] {
        GoalProgress.make(period: period, loopActive: loopActive, now: now, calendar: .current, glucose: store.glucoseReadings,
                          meals: store.meals, weights: store.weights, settings: store.settings)
    }

    var body: some View {
        Section {
            ForEach(goals) { goal in row(goal) }
        } header: {
            Text("Objectifs · \(period.label)")
        }
    }

    private func row(_ goal: GoalProgress) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(goal.kind.title)
                Text(targetText(goal)).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(statusText(goal)).font(.subheadline.bold()).foregroundStyle(statusColor(goal))
                if !goal.isDay {
                    Text(goal.average.map { "moyenne \(value($0, goal.kind))" } ?? "moyenne —")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func targetText(_ goal: GoalProgress) -> String {
        guard let target = goal.target else { return "Objectif : —" }
        let sign = goal.kind == .timeBelow ? "< " : goal.direction == .atLeast ? "≥ " : "≤ "
        return "Objectif : \(sign)\(value(target, goal.kind))"
    }

    private func statusText(_ goal: GoalProgress) -> String {
        if goal.isDay {
            switch goal.dayState {
            case .reached: return "Atteint"
            case .notYet: return "Pas encore"
            case .unknown: return Self.dash
            }
        }
        return goal.daysCounted == 0 ? Self.dash : "\(goal.daysReached) j sur \(goal.daysCounted)"
    }

    private func statusColor(_ goal: GoalProgress) -> Color {
        guard goal.isDay else { return Theme.neutral }
        switch goal.dayState {
        case .reached: return Theme.good
        case .notYet: return Theme.warning
        case .unknown: return Theme.muted
        }
    }

    private func value(_ number: Double, _ kind: GoalProgress.Kind) -> String {
        "\(number.fr(kind.digits)) \(kind.unit)"
    }
}

private extension GoalProgress.Kind {
    var title: String {
        switch self {
        case .timeInRange: "Temps dans la cible"
        case .timeBelow: "Temps sous 70"
        case .protein: "Protéines"
        case .calories: "Calories"
        case .fat: "Lipides"
        case .satFat: "Graisses saturées"
        case .fiber: "Fibres"
        case .salt: "Sel"
        case .weight: "Poids"
        }
    }

    var unit: String {
        switch self {
        case .timeInRange, .timeBelow: "%"
        case .calories: "kcal"
        case .weight: "kg"
        default: "g"
        }
    }

    var digits: Int { self == .salt || self == .weight || self == .timeBelow ? 1 : 0 }
}
