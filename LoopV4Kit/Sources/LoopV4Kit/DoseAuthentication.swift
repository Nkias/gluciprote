import Foundation
import LocalAuthentication

/// Ce que la confirmation d'une dose demande à iOS (remplacé dans les essais).
public protocol DoseAuthenticating {
    func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool
    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, Error?) -> Void)
}
extension LAContext: DoseAuthenticating {}

/// Face ID ou code avant une dose. Loop laissait partir la dose quand iOS disait l'identification
/// indisponible : ici, sans identification réussie, rien ne part, et l'écran le dit.
public enum DoseAuthentication {
    public enum Outcome: Equatable, Sendable { case confirmed, refused, unavailable }

    public static let unavailableTitle = "Aucune insuline envoyée"
    public static let unavailableText = "Face ID et le code de l'iPhone sont indisponibles : la dose n'est pas partie. "
        + "Vérifie qu'un code est activé dans les réglages de l'iPhone, puis recommence."

    /// Réponse toujours rendue sur le fil principal.
    public static func request(_ reason: String, context: DoseAuthenticating = LAContext(),
                               completion: @escaping @Sendable (Outcome) -> Void) {
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            DispatchQueue.main.async { completion(.unavailable) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async { completion(ok ? .confirmed : .refused) }
        }
    }
}
