// Textes de la carte « Bolus duo » ou « Bolus carré », la même sur l'écran Loop et le Dashboard (V103) : envoyé, reste,
// total, prochain envoi, puis le résultat pendant 4 h. Affichage seul, fonctions pures.
import Foundation

public struct SplitBolusStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case active, done, stopped }

    /// Durée d'affichage après la fin du plan (décision de conception).
    public static let shownAfterEnd: TimeInterval = 4 * 3600

    public let phase: Phase
    /// « Bolus duo en cours », « Bolus duo terminé à 16:21 : 4,30 U envoyées », « Bolus duo arrêté à 16:02 ».
    public let title: String
    /// « Envoyé 2,15 U · Reste 2,15 U · Total 4,30 U ».
    public let amounts: String?
    /// « Prochain envoi : 2,15 U à 16:21 » ; pour un carré, avec l'heure du dernier envoi.
    public let next: String?
    /// Raison d'un report, d'un arrêt ou d'un envoi non confirmé.
    public let note: String?
    /// Part envoyée, de 0 à 1.
    public let progress: Double
    /// (V104) Prévision sous 70 mg/dL : la carte porte le bouton qui rouvre la fenêtre de validation.
    public private(set) var needsValidation = false

    /// nil : rien à montrer (aucun plan, ou plan fini depuis plus de 4 h).
    public init?(record: SplitBolusRecord?, now: Date, timeZone: TimeZone = .current) {
        guard let record, record.plan.totalUnits > 0 else { return nil }
        let plan = record.plan, name = plan.kind.titleLabel
        let sent = plan.sentUnits, total = plan.totalUnits
        progress = min(max(sent / total, 0), 1)
        note = record.note
        if record.isActive {
            phase = .active
            let asked = record.pendingValidation(now: now)
            needsValidation = asked != nil
            title = asked?.title ?? "\(name) en cours"
            amounts = "Envoyé \(Self.units(sent)) · Reste \(Self.units(record.committedUnits)) · Total \(Self.units(total))"
            next = asked.map { "\(Self.units($0.nextUnits)) à valider avant \(LoopActions.time($0.deadline, timeZone))" }
                ?? Self.nextText(record, now: now, timeZone: timeZone)
            return
        }
        guard let ended = record.endedAt ?? plan.sends.compactMap(\.sentAt).max(),
              now.timeIntervalSince(ended) < Self.shownAfterEnd else { return nil }
        next = nil
        let time = LoopActions.time(ended, timeZone)
        if record.unconfirmed == true {
            // Compté envoyé par prudence, jamais confirmé par la pompe : pas de « terminé ».
            phase = .stopped
            title = "\(name) à vérifier dans la pompe"
            amounts = "\(Self.units(sent)) comptées envoyées sur \(Self.units(total)), dernier envoi non confirmé"
        } else if total - sent < SplitBolusPlan.pumpStepUnits / 2 {
            phase = .done
            title = "\(name) terminé à \(time) : \(Self.units(sent)) envoyées"
            amounts = nil
        } else {
            phase = .stopped
            title = "\(name) arrêté à \(time)"
            amounts = "\(Self.units(sent)) envoyées sur \(Self.units(total)), \(Self.units(total - sent)) non envoyées"
        }
    }

    private static func nextText(_ record: SplitBolusRecord, now: Date, timeZone: TimeZone) -> String? {
        let sends = record.plan.sends
        if let i = record.inFlightIndex, sends.indices.contains(i) { return "Envoi en cours : \(units(sends[i].units))" }
        let pending = sends.filter { $0.status == .pending }
        guard let first = pending.first, let last = pending.last else { return nil }
        // Heure passée depuis plus d'une minute : l'envoi attend, sa raison est dans la note.
        let late = now.timeIntervalSince(first.date) > 60
        let hour = LoopActions.time(first.date, timeZone)
        let text = "Prochain envoi : \(units(first.units)) " + (late ? "en attente, prévu à \(hour)" : "à \(hour)")
        return record.plan.kind == .square && pending.count > 1 ? text + " · fin à \(LoopActions.time(last.date, timeZone))" : text
    }

    static func units(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",") + " U"
    }
}

extension SplitBolusRunner {
    /// La carte a quelque chose à montrer : plan en cours, fini depuis moins de 4 h, ou alerte de pompe.
    public func isCardShown(now: Date) -> Bool {
        pumpAlertShown || SplitBolusStatus(record: record, now: now) != nil
    }
}
