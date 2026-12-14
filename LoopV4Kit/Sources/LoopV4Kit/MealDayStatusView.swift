import SwiftUI

/// Repas du jour prêts à afficher : une ligne par repas et la ligne du bilan (L6-T2).
public struct MealDayStatusSnapshot: Equatable, Sendable {
    public var lines: [MealDayStatus.Line]
    public var summary: String
    public init(lines: [MealDayStatus.Line], summary: String) { self.lines = lines; self.summary = summary }
}

public enum MealDayStatusFeed {
    /// Branché par Loop au lancement (repas et heures de Gluciprote) ; nil : rien n'est affiché.
    nonisolated(unsafe) public static var provider: ((Date) -> MealDayStatusSnapshot?)?
}

/// Lignes des repas du jour : vert (délivré), orange (à vérifier), gris (rien d'attendu encore).
public struct MealDayStatusView: View {
    private let lines: [MealDayStatus.Line]
    private let summary: String?

    public init(lines: [MealDayStatus.Line], summary: String?) {
        self.lines = lines
        self.summary = summary
    }

    private func color(_ tone: MealDayStatus.Tone) -> Color {
        switch tone {
        case .green: return .green
        case .orange: return .orange
        case .gray: return .secondary
        }
    }

    public var body: some View {
        if !lines.isEmpty || summary != nil {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text).foregroundStyle(color(line.tone))
                }
                if let summary { Text(summary).foregroundStyle(.secondary) }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
        }
    }
}
