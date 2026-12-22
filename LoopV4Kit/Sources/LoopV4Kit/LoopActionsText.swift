import Foundation

/// Formats du journal des actions (« 1,5 », « 14:05 »), heure de l'iPhone.
public enum LoopActionsText {
    public static func number(_ value: Double) -> String {
        let text = String(format: "%.2f", value)
        return text.replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: ".", with: ",")
    }

    public static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
