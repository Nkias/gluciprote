import Foundation

// État des repas du jour (points 34 et 41 de la v99) : une ligne par repas d'après les heures de Configuration, et
// la ligne du bilan « Repas saisis ». Fonction pure : l'heure, le fuseau et les repas viennent de l'appelant.
public enum MealDayStatus {
    /// Un repas attendu aujourd'hui (nom et heure en minutes depuis minuit, d'après Configuration › Heures des repas).
    public struct Slot: Equatable, Sendable {
        public var name: String
        public var minutes: Int
        public init(name: String, minutes: Int) { self.name = name; self.minutes = minutes }
    }

    /// Où en est l'insuline d'un repas saisi.
    public enum Delivery: Equatable, Sendable {
        /// Bolus délivré, confirmé par la pompe.
        case confirmed
        /// Bolus envoyé à la pompe, pas encore confirmé.
        case sentUnconfirmed
        /// Dose notée au stylo ou au PDM : Loop ne l'a pas envoyée.
        case pen
        /// Repas saisi sans insuline.
        case none
    }

    /// Un repas saisi aujourd'hui.
    public struct Entry: Equatable, Sendable {
        public var date: Date
        public var units: Double
        public var grams: Double
        public var delivery: Delivery
        public init(date: Date, units: Double, grams: Double, delivery: Delivery) {
            self.date = date; self.units = units; self.grams = grams; self.delivery = delivery
        }
    }

    public enum Tone: Equatable, Sendable { case green, orange, gray }

    public struct Line: Equatable, Sendable {
        public var text: String
        public var tone: Tone
    }

    /// Un repas saisi compte pour le repas dont l'heure est la dernière à au plus cette avance de lui.
    public static let slotLeadTime: TimeInterval = 60 * 60

    /// Une ligne par repas, dans l'ordre des heures.
    public static func lines(slots: [Slot], entries: [Entry], now: Date, timeZone: TimeZone) -> [Line] {
        let calendar = gregorian(timeZone)
        let ordered = slots.sorted { $0.minutes < $1.minutes }
        return ordered.enumerated().map { index, slot in
            let mine = entries.filter { slotIndex(for: $0.date, in: ordered, calendar: calendar) == index }
                .sorted { $0.date < $1.date }
            return line(slot: slot, entries: mine, now: now, calendar: calendar)
        }
    }

    /// « Repas saisis : aucun » ou « 2 repas, 74 g ».
    public static func summary(entries: [Entry]) -> String {
        guard !entries.isEmpty else { return "Repas saisis : aucun" }
        let grams = entries.reduce(0) { $0 + $1.grams }
        let count = entries.count == 1 ? "1 repas" : "\(entries.count) repas"
        return "\(count), \(LoopActions.number(grams, digits: 0)) g"
    }

    // MARK: - Détail

    private static func line(slot: Slot, entries: [Entry], now: Date, calendar: Calendar) -> Line {
        func units(_ list: [Entry]) -> String { LoopActions.number(list.reduce(0) { $0 + $1.units }) + " U" }
        let confirmed = entries.filter { $0.delivery == .confirmed }
        let sent = entries.filter { $0.delivery == .sentUnconfirmed }
        let pen = entries.filter { $0.delivery == .pen }
        if let first = confirmed.first {
            return Line(text: "\(slot.name) : bolus délivré, \(units(confirmed)) à \(clock(first.date, calendar))", tone: .green)
        }
        if let first = sent.first {
            return Line(text: "\(slot.name) : bolus envoyé à \(clock(first.date, calendar)), pompe pas encore confirmée", tone: .orange)
        }
        if let first = pen.first {
            return Line(text: "\(slot.name) : \(units(pen)) notés à \(clock(first.date, calendar)) (stylo / PDM)", tone: .gray)
        }
        if let first = entries.first {
            return Line(text: "\(slot.name) : repas saisi à \(clock(first.date, calendar)), aucun bolus", tone: .orange)
        }
        let due = calendar.date(bySettingHour: slot.minutes / 60, minute: slot.minutes % 60, second: 0, of: now)
        return Line(text: "\(slot.name) : aucun repas saisi, aucun bolus", tone: due.map { now >= $0 } == true ? .orange : .gray)
    }

    private static func slotIndex(for date: Date, in slots: [Slot], calendar: Calendar) -> Int? {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        let lead = slotLeadTime / 60
        let eligible = slots.indices.filter { Double(slots[$0].minutes) - lead <= minutes }
        return eligible.last ?? slots.indices.first
    }

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// « 6:37 », comme dans la spec (pas de zéro devant l'heure).
    private static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
