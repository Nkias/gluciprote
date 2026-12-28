import Foundation

// Mode des alertes « Toutes / Essentielles » (point 63 de la v99, validé en conception) : inventaire des points
// d'envoi de notifications de Loop et de Gluciprote, classés en « essentielle » ou non. Ce fichier ne filtre rien :
// le filtre (L9-T2) lira `AlertsCatalog.isEssential` ; la coupure (`AlertsMuteStore.keptIdentifiers`) garde son
// périmètre actuel quel que soit le mode.

public enum AlertsMode: String, CaseIterable, Identifiable, Sendable {
    case all, essential

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "Toutes"
        case .essential: return "Essentielles"
        }
    }
}

/// Mode choisi, dans l'App Group pour que Loop et Gluciprote appliquent le même. Défaut « Toutes » : une clé absente
/// ou illisible ne réduit jamais les alertes.
public final class AlertsModeStore: @unchecked Sendable {
    public static let key = "loopv4.alertsMode"
    public static let didChange = Notification.Name("LoopV4AlertsModeDidChange")

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    public var mode: AlertsMode {
        get { (defaults.string(forKey: Self.key)).flatMap(AlertsMode.init(rawValue:)) ?? .all }
        set {
            defaults.set(newValue.rawValue, forKey: Self.key)
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
}

/// Une famille de notifications : identifiant exact ou préfixe, avec sa classe.
public struct AlertCatalogEntry: Sendable, Equatable {
    public enum Match: Sendable, Equatable { case exact, prefix }

    public let identifier: String
    public let match: Match
    public let essential: Bool
    /// Fichier d'origine, pour retrouver l'envoi dans le code.
    public let source: String

    func matches(_ other: String) -> Bool {
        match == .exact ? other == identifier : other.hasPrefix(identifier)
    }
}

public enum AlertsCatalog {
    private static func e(_ id: String, _ source: String, prefix: Bool = false) -> AlertCatalogEntry {
        AlertCatalogEntry(identifier: id, match: prefix ? .prefix : .exact, essential: true, source: source)
    }

    private static func n(_ id: String, _ source: String, prefix: Bool = false) -> AlertCatalogEntry {
        AlertCatalogEntry(identifier: id, match: prefix ? .prefix : .exact, essential: false, source: source)
    }

    /// Hypo réelle ou prévue, chute rapide, garde anti-hypo.
    static let hypo: [AlertCatalogEntry] = [
        e("loopv4.hypoGuard", "LoopModeCenter.swift"),
        e("glucoprot.hypoNow", "AlertMonitor.swift"),
        e("glucoprot.hypo", "AlertMonitor.swift"),
        e("glucoprot.fastFall", "AlertMonitor.swift"),
        e("glucoprot.island.low", "IslandController.swift"),
        e("glucoprot.alcohol.", "AlcoholReminder.swift", prefix: true),
    ]

    /// Hyper qui dure : « hyper » et l'îlot haut gardés par prudence (la durée n'est pas lisible dans l'identifiant).
    static let hyper: [AlertCatalogEntry] = [
        e("glucoprot.hyper", "AlertMonitor.swift"),
        e("glucoprot.island.high", "IslandController.swift"),
    ]

    /// Toute dose qui attend un geste (Face ID, bloquée, non partie) et tout ce qui demande une saisie de repas.
    static let doses: [AlertCatalogEntry] = [
        e("loopv4.bolusProposal", "BolusProposalCenter.swift", prefix: true),
        e("loopv4.bolusBlocked", "BolusProposalCenter.swift"),
        e("loopv4.bolusSuggestion", "BolusProposalCenter.swift"),
        e("loopv4.bolusAutomatic", "BolusProposalCenter.swift"),
        e("loopv4.bolusCeiling", "LoopDataManager.swift"),
        e("loopv4.autoMeal", "BolusProposalCenter.swift"),
        e("loopv4.announcedMeal", "BolusProposalCenter.swift", prefix: true),
        e("loopv4.offMealRise", "BolusProposalCenter.swift"),
        e("loopv4.splitValidation", "BolusProposalCenter+SplitBolus.swift", prefix: true),
        e("loopv4.tempBasalProposal", "TempBasalProposal.swift", prefix: true),
        e("loopv4.basalCut", "LoopModeCenter.swift", prefix: true),
        e("loopv4.pumpCheck.", "PumpCheckCenter.swift", prefix: true),
        e("gluciprote.prebolus", "PreBolusNotifier.swift", prefix: true),
        e("glucoprot.unmatchedInsulin.", "UnmatchedInsulin.swift", prefix: true),
        e("glucoprot.mealFollowUp", "MealFollowUpReminder.swift"),
        e("bolusFailure", "NotificationManager.swift"),
    ]

    /// Panne d'appareil (capteur, pompe, patch, réservoir), Loop arrêté ou sans boucle depuis 1 h et 2 h.
    static let devices: [AlertCatalogEntry] = [
        e("glucoprot.pumpFailure", "AlertMonitor.swift"),
        e("loopv4.sensorGuard.open", "LoopModeCenter.swift"),
        e("loopv4.sensorGuard.warning", "LoopModeCenter.swift"),
        e("loopv4.sensorGuard.held", "LoopDataManager.swift"),
        e("loopv4.pairing", "LoopModeCenter.swift"),
        e("glucoprot.loop.terminated", "AppDelegate.swift"),
        e("loopNotRunning3600.0", "AlertManager.swift"),
        e("loopNotRunning7200.0", "AlertManager.swift"),
        e("insulinActionRecovery", "InsulinActionStore.swift"),
    ]

    /// Rappels du repas habituel.
    static let mealReminders: [AlertCatalogEntry] = [
        e("glucoprot.island.meal.", "MealSchedule.swift", prefix: true),
        e("glucoprot.mealDraft.", "MealDraftStore.swift", prefix: true),
    ]

    /// (V104, décision de conception) Rappel d'export vers le Mac : essentiel, les journaux risquent d'être écrasés.
    static let dataKeeping: [AlertCatalogEntry] = [
        e("glucoprot.export.", "ExportReminder.swift", prefix: true),
    ]

    /// Informations qui ne demandent aucun geste : elles ne sonnent pas en mode « Essentielles » (le journal des
    /// alertes les garde).
    static let others: [AlertCatalogEntry] = [
        n("glucoprot.fastRise", "AlertMonitor.swift"),
        n("glucoprot.aboveExpected", "AlertMonitor.swift"),
        n("glucoprot.health.", "AlertMonitor.swift", prefix: true),
        n("glucoprot.weight.", "WeightReminder.swift", prefix: true),
        n("glucoprot.bilan.", "MonthlyReview.swift", prefix: true),
        n("glucoprot.basal.", "Basal.swift", prefix: true),
        n("suivi.prise-de-sang.", "CareAgenda.swift", prefix: true),
        n("loopv4.debrief", "GhostDebrief.swift"),
        n("loopv4.action.", "GhostConnector.swift", prefix: true),
        n("loopv4.timing.", "LoopDataManager.swift", prefix: true),
        n("loopv4.sensorGuard.resume", "LoopModeCenter.swift"),
        n("loopNotRunning1200.0", "AlertManager.swift"),
        n("loopNotRunning2400.0", "AlertManager.swift"),
        n("remoteBolus", "NotificationManager.swift"),
        n("remoteCarbs", "NotificationManager.swift"),
        n("missedMeal", "NotificationManager.swift"),
    ]

    public static let entries: [AlertCatalogEntry] = hypo + hyper + doses + devices + mealReminders + dataKeeping + others

    /// Entrée qui couvre l'identifiant ; nil si l'identifiant n'est pas inventorié.
    public static func entry(for identifier: String) -> AlertCatalogEntry? {
        entries.first { $0.matches(identifier) }
    }

    /// Essentielle ? Un identifiant inconnu (alerte d'un gestionnaire de pompe ou de capteur, nouvelle notification)
    /// est essentiel : le mode « Essentielles » ne doit jamais faire taire ce qui n'a pas été classé.
    public static func isEssential(_ identifier: String) -> Bool {
        entry(for: identifier)?.essential ?? true
    }
}
