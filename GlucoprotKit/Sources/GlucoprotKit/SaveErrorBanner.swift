import SwiftUI

/// Écran Repas : bandeau tant que le dernier enregistrement a échoué (V104). Lecture seule, il disparaît
/// à la première écriture réussie.
struct SaveErrorBanner: View {
    @Environment(Store.self) private var store

    static let message = "Dernier enregistrement impossible : libère de la place sur l'iPhone."

    /// Motif court : la phrase d'une erreur système, sans son domaine ni ses détails.
    static func shortReason(_ error: String) -> String {
        var text = error
        if let domain = error.range(of: "Error Domain="),
           let open = error[domain.upperBound...].firstIndex(of: "\""),
           let close = error[error.index(after: open)...].firstIndex(of: "\"") {
            text = String(error[error.index(after: open)..<close])
        }
        return String(text.prefix { !$0.isNewline }.prefix(100))
    }

    var body: some View {
        if let error = store.saveError {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label(Self.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.bold())
                    Text(Self.shortReason(error))
                        .font(.caption)
                }
                .foregroundStyle(Theme.warning)
                .listRowBackground(Theme.warningSoft)
            }
        }
    }
}
