// Case de quantité (V103) : toucher la case sélectionne le nombre entier, la frappe le remplace. Dans une case étroite
// alignée à droite, le curseur se plaçait devant le chiffre et rien ne permettait de passer derrière.
import SwiftUI
import UIKit

private struct SelectAllOnFocus: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard let field = note.object as? UITextField else { return }
                // Au tour suivant : le toucher a fini de placer le curseur et `focused` est à jour.
                DispatchQueue.main.async {
                    guard focused, field.isFirstResponder else { return }
                    field.selectAll(nil)
                }
            }
    }
}

extension View {
    /// À poser sur une case de nombre : son contenu est sélectionné dès qu'elle est touchée.
    func selectsAllOnFocus() -> some View { modifier(SelectAllOnFocus()) }
}
