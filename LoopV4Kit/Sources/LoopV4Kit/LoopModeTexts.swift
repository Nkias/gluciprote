import Foundation

// Textes du mode de boucle, du bandeau et de « Dernier bolus » (point 21, 36, 37, 38 de la v99) : fonctions pures,
// l'heure et le fuseau viennent de l'appelant.
public enum LoopModeTexts {
    /// Bandeau du mode fermé quand Loop pilote la pompe (point 36) : trois phrases.
    public static let closedBannerLines = [
        "Loop règle la basale tout seul.",
        "Au-dessus de 190, il envoie seul une correction.",
        "Il ne fait jamais le bolus d'un repas : pour manger, touche « Je mange »."
    ]

    /// Début de la ligne du bandeau qui dit d'où viennent les décisions d'insuline (point 37).
    public static let decisionsPrefix = "Décisions : "

    /// Libellé du bloc BOUCLE et du réglage : Loop envoie les ordres à la pompe, que les décisions viennent de lui ou non.
    public static let pumpCommandedByLabel = "Pompe commandée par"

    /// Qui décide, écrit en clair. Le « fantôme » est l'algorithme sur mesure de Gluciprote : en boucle ouverte il ne
    /// fait que simuler, mais quand il est choisi avec Loop en semi-fermée ou fermée, Loop envoie ses décisions
    /// à la pompe, qui sont donc réelles.
    public static func decisionsName(_ algorithm: AutomaticAlgorithm) -> String {
        switch algorithm {
        case .loopOriginal: return "algorithme d'origine de Loop"
        case .custom: return "algorithme Gluciprote (celui du fantôme, ici ses décisions sont réelles)"
        case .trio: return "algorithme de Trio (oref1)"
        }
    }

    /// Valeur de « Dernier bolus » : l'heure d'abord, comme « Dernier repas » (point 38).
    public static func lastBolusValue(units: Double?, date: Date?, now: Date, timeZone: TimeZone) -> String {
        guard let units, let date else { return noBolusToday }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = LoopActions.time(date, timeZone)
        let amount = "\(LoopActions.number(units)) U"
        if calendar.isDate(date, inSameDayAs: now) { return "\(time) · \(amount)" }
        let day: String
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            day = "hier "
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "fr_FR")
            formatter.timeZone = timeZone
            formatter.dateFormat = "dd/MM"
            day = "le \(formatter.string(from: date)) "
        }
        return "\(day)\(time) · \(amount), \(noBolusToday)"
    }

    public static let noBolusToday = "aucun aujourd'hui"

    /// Boucle ouverte d'office par la garde capteur (point 21). `resumeAt` : heure estimée du retour, nil si le capteur
    /// ne mesure pas encore.
    public static func sensorOpenLine(silentMinutes: Int?, resumeAt: Date?, timeZone: TimeZone) -> String {
        let silent = silentMinutes.map { "capteur sans mesure depuis \(max($0, 0)) min" } ?? "capteur sans mesure"
        let back = "Retour en fermée automatique dès \(SensorGuard.resumeMinimumReadings) mesures régulières"
            + (resumeAt.map { " (vers \(LoopActions.time($0, timeZone)))" } ?? "") + "."
        return "Boucle ouverte d'office : \(silent). \(back)"
    }

    /// Bouton qui rétablit tout de suite le mode d'avant la garde capteur.
    public static func resumeButton(_ mode: LoopMode) -> String {
        mode == .closed ? "Revenir en fermée" : "Revenir en semi-fermée"
    }
}
