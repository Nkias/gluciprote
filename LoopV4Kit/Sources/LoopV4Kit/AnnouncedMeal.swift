import Foundation

/// « Je mange » : l'utilisateur annonce un repas, la dose de départ est calculée ici (calcul pur, sans effet de bord).
/// Le premier geste passe toujours par l'écran Bolus (Face ID) ; la suite par l'envoi automatique de repas.

/// Type de repas annoncé.
public enum AnnouncedMealType: String, Codable, CaseIterable, Sendable {
    case usual, restaurant, fastFood, snack, apero, gouter

    public var label: String {
        switch self {
        case .usual: return "Repas habituel"
        case .restaurant: return "Restaurant"
        case .fastFood: return "Fast-food"
        case .snack: return "Grignotage"
        case .apero: return "Apéro (avec alcool)"
        case .gouter: return "Goûter (sans alcool)"
        }
    }

    public var explanation: String {
        switch self {
        case .usual: return "Un repas comme d'habitude à cette heure-ci."
        case .restaurant: return "Plus copieux, plus gras, souvent un dessert."
        case .fastFood: return "Sucres rapides et gras : la montée arrive vite."
        case .snack: return "Un petit en-cas sur le pouce."
        case .apero:
            return "L'alcool fait baisser la glycémie plusieurs heures après. Dose prudente et surveillance de l'hypo pendant 6 h."
        case .gouter: return "Sucré ou salé, sans alcool. Dose selon la montée."
        }
    }

    /// Dose calculée sur une collation (et non sur un repas principal).
    public var isSnackSized: Bool { self == .snack || self == .apero || self == .gouter }
    /// Un repas copieux ou gras : une deuxième vague de glycémie est possible.
    public var hasSecondWave: Bool { self == .restaurant || self == .fastFood }
    public var isAlcohol: Bool { self == .apero }
}

/// Réglages de « Je mange » : taille (multiplicateur de la référence) et part (départ ou totale) par type.
public struct AnnouncedMealSettings: Codable, Equatable, Sendable {
    public var size: [AnnouncedMealType: Double]
    /// Part de départ pour les types repas ; part totale du type pour l'apéro et le goûter.
    public var share: [AnnouncedMealType: Double]

    public init(size: [AnnouncedMealType: Double], share: [AnnouncedMealType: Double]) {
        self.size = size
        self.share = share
    }

    public static let `default` = AnnouncedMealSettings(
        size: [.usual: 1, .restaurant: 1.3, .fastFood: 1, .snack: 0.25, .apero: 1, .gouter: 1],
        share: [.usual: 0.6, .restaurant: 0.5, .fastFood: 0.7, .snack: 0.6, .apero: 0.5, .gouter: 0.8])

    /// Première dose en part d'un repas habituel (taille × part de départ), pour les types repas ; nil pour l'apéro et le
    /// goûter (part d'une collation). Grignotage par défaut : ×0,25 × 60 % = 15 %. Avant plafonds (recommandation de
    /// Loop, plancher de 90).
    public func firstShareOfUsualMeal(_ type: AnnouncedMealType) -> Double? {
        guard type != .apero, type != .gouter else { return nil }
        let s = clamped()
        return (s.size[type] ?? 1) * (s.share[type] ?? 0.5)
    }

    /// Ramène chaque valeur dans ses bornes : taille ×0,1 à ×2 ; part 0 à 80 % (0 à 100 % pour apéro et goûter).
    public func clamped() -> AnnouncedMealSettings {
        var result = self
        for type in AnnouncedMealType.allCases {
            let defaults = AnnouncedMealSettings.default
            let size = self.size[type] ?? defaults.size[type] ?? 1
            let share = self.share[type] ?? defaults.share[type] ?? 0.5
            let maxShare = (type == .apero || type == .gouter) ? 1.0 : 0.8
            result.size[type] = min(2, max(0.1, size.isFinite ? size : 1))
            result.share[type] = min(maxShare, max(0, share.isFinite ? share : 0.5))
        }
        return result
    }
}

/// Repère de calcul : le moment et les glucides de l'habitude retenue.
public struct AnnouncedMealReference: Equatable, Sendable {
    public var moment: MealMoment
    public var carbs: Double

    public init(moment: MealMoment, carbs: Double) {
        self.moment = moment
        self.carbs = carbs
    }
}

/// Dose proposée pour un repas annoncé.
public struct AnnouncedMealPlan: Equatable, Sendable {
    public var type: AnnouncedMealType
    public var moment: MealMoment
    public var carbs: Double
    public var totalUnits: Double
    public var firstUnits: Double
    public var reason: String
    /// Recommandation de Loop pour ces glucides, affichée sur l'écran Bolus (« Bolus recommandé ») ; nil si inconnue.
    public var loopRecommendation: Double?
    /// Raisons d'exiger Face ID (point 61) : vide si la dose peut partir sur le seul geste « Je mange ».
    public var faceIDReasons: [DoseOrigin.FaceIDReason]
    public var requiresFaceID: Bool { !faceIDReasons.isEmpty }
    /// (V104) De quoi refaire la dose avec des glucides multipliés ; nil : impossible à l'identique (plafond de la
    /// recommandation de Loop, aucune dose).
    public var basis: AnnouncedMealBasis?

    public init(type: AnnouncedMealType, moment: MealMoment, carbs: Double, totalUnits: Double,
                firstUnits: Double, reason: String, loopRecommendation: Double? = nil,
                faceIDReasons: [DoseOrigin.FaceIDReason] = []) {
        self.faceIDReasons = faceIDReasons
        self.loopRecommendation = loopRecommendation
        self.type = type
        self.moment = moment
        self.carbs = carbs
        self.totalUnits = totalUnits
        self.firstUnits = firstUnits
        self.reason = reason
    }
}

/// (V104) Entrées du calcul d'un « Je mange », gardées dans l'épisode pour « Repas plus gros / plus petit ».
public struct AnnouncedMealBasis: Codable, Equatable, Sendable {
    public var carbs: Double
    public var carbRatio: Double
    /// nil : pas de glycémie fraîche (correction nulle).
    public var glucose: Double?
    public var target: Double?
    public var sensitivity: Double
    public var insulinOnBoard: Double
    /// Part du type (apéro et goûter) ; 1 pour les types repas.
    public var share: Double
    /// Bolus faits à la main avant l'annonce, retirés du total (posé à la reprise).
    public var userBolus: Double = 0

    /// Total avant plafonds et bolus à la main, arrondi au pas de la pompe.
    private func total(_ choice: MealTimeDose.Choice?) -> Double {
        let units = choice.map {
            AnnouncedMealWholeDose.units(carbs: carbs, choice: $0, carbRatio: carbRatio, glucose: glucose, target: target,
                                         sensitivity: sensitivity, insulinOnBoard: insulinOnBoard)
        } ?? AnnouncedMealWholeDose.units(carbs: carbs, carbRatio: carbRatio, glucose: glucose, target: target,
                                          sensitivity: sensitivity, insulinOnBoard: insulinOnBoard)
        return CorrectionPolicy.roundDown(max(0, units * share))
    }

    /// Total du repas à couvrir. `choice` nil : exactement la dose prévue à l'annonce.
    public func units(for choice: MealTimeDose.Choice?) -> Double {
        max(0, min(total(choice), BolusCeiling.limit) - userBolus)
    }

    /// Borné par le bolus maximum de Loop et 25 U ; nil : plafond illisible.
    public func scaled(choice: MealTimeDose.Choice, maxBolus: Double?) -> MealTimeDose.Scaled? {
        guard let split = AutoMealCeiling.split(total: units(for: choice), maxBolus: maxBolus) else { return nil }
        return MealTimeDose.Scaled(units: split.capped,
                                   surplus: split.surplus + max(0, total(choice) - BolusCeiling.limit))
    }
}

public enum AnnouncedMeal {
    /// Plancher de la dose de départ, propre à « Je mange » (`AutoMealDosing.glucoseFloor` reste à 100).
    public static let glucoseFloor = 90.0
    /// Deuxième vague (restaurant, fast-food) : entre 2 h et 3 h après le départ.
    public static let secondWaveStart: TimeInterval = 2 * 3600
    public static let secondWaveWindow: TimeInterval = 3 * 3600
    /// Entre 2 h et 3 h : envoi seulement si glycémie ≥ 180 et pente sur 15 min ≥ +0,5 mg/dL/min.
    public static let secondWaveGlucose = 180.0
    public static let secondWaveSlope = 0.5
    /// Apéro : surveillance de l'hypo pendant 6 h, alerte si prévision sous 80.
    public static let aperoWatch: TimeInterval = 6 * 3600
    public static let aperoAlertGlucose = 80.0

    /// Une glycémie plus vieille que 15 min ne permet pas de dose de départ.
    static let glucoseFreshness: TimeInterval = 15 * 60

    private static let mainMoments: [MealMoment] = [.breakfast, .lunch, .dinner]
    private static let snackMoments: [MealMoment] = [.morningSnack, .afternoonSnack, .eveningSnack]

    /// Une habitude de collation ne sert que si son heure habituelle est à 3 h au plus de maintenant.
    static let snackReach: Double = 180

    /// Habitude de référence : repas principal le plus proche de l'heure pour les repas ;
    /// collation la plus proche (à 3 h au plus) pour apéro et goûter, sinon 25 % du repas principal le plus proche.
    public static func reference(type: AnnouncedMealType, habits: [MealHabit], now: Date,
                                 timeZone: TimeZone) -> AnnouncedMealReference? {
        let main = nearest(in: mainMoments, habits: habits, now: now, timeZone: timeZone)
        switch type {
        case .usual, .restaurant, .fastFood, .snack:
            return main.map { AnnouncedMealReference(moment: $0.moment, carbs: $0.estimatedCarbs) }
        case .apero, .gouter:
            if let snack = nearest(in: snackMoments, habits: habits, now: now, timeZone: timeZone),
               timeOfDayDistance(snack, now: now, timeZone: timeZone) <= snackReach {
                return AnnouncedMealReference(moment: snack.moment, carbs: snack.estimatedCarbs)
            }
            return main.map { AnnouncedMealReference(moment: $0.moment, carbs: $0.estimatedCarbs * 0.25) }
        }
    }

    /// Calcule la dose totale et la dose de départ.
    public static func plan(type: AnnouncedMealType, reference: AnnouncedMealReference,
                            settings: AnnouncedMealSettings, carbRatio: Double, sensitivity: Double,
                            glucose: Double?, glucoseDate: Date?, insulinOnBoard: Double?,
                            loopRecommendation: Double?, now: Date, target: Double? = nil,
                            forecastMinimum: Double? = nil) -> AnnouncedMealPlan {
        let s = settings.clamped()
        let size = (type == .apero || type == .gouter) ? 1.0 : (s.size[type] ?? 1)
        let share = s.share[type] ?? 0.5
        let carbs = max(0, reference.carbs * size)

        // Points 61 et 62 : toute la dose part au geste (plus de première part), calculée sur les glucides.
        // `target` absente : correction nulle. Apéro et goûter gardent leur part totale du type.
        var total = AnnouncedMealWholeDose.units(
            carbs: carbs, carbRatio: carbRatio, glucose: freshGlucose(glucose, glucoseDate, now), target: target,
            sensitivity: sensitivity, insulinOnBoard: insulinOnBoard ?? .nan)
        if type == .apero || type == .gouter { total *= share }
        total = min(total, BolusCeiling.limit)
        // (V104) Dose de la formule seule, avant la recommandation de Loop : sert à savoir si celle-ci la plafonne.
        let uncapped = CorrectionPolicy.roundDown(max(0, total))
        // Recommandation de Loop illisible (non finie ou négative) : refus explicite, aucune dose.
        // Recommandation absente : aucun plafond connu, la fonction refuse elle-même (0 U, « recommandation indisponible »).
        let recoUnavailable = loopRecommendation == nil
        if let reco = loopRecommendation { total = reco.isFinite && reco >= 0 ? min(total, reco) : 0 } else { total = 0 }
        // Insuline active inconnue : calcul refusé (0 U), jamais traitée comme 0.
        if insulinOnBoard == nil || !(insulinOnBoard?.isFinite ?? false) { total = 0 }
        total = CorrectionPolicy.roundDown(max(0, total))
        if carbs > 0, total > 0, sensitivity <= 0 || freshGlucose(glucose, glucoseDate, now) == nil { total = 0 }
        let first = total
        let faceID = DoseOrigin.faceIDReasons(insulinOnBoard: insulinOnBoard, glucose: freshGlucose(glucose, glucoseDate, now),
                                              forecastMinimum: forecastMinimum)

        let reason = recoUnavailable
            ? "Je mange : recommandation indisponible, aucune dose calculée."
            : "Je mange : \(type.label.lowercased()), \(decimal(carbs, 0)) g estimés, "
            + "\(decimal(total, 2)) U en une fois."
        var plan = AnnouncedMealPlan(type: type, moment: reference.moment, carbs: carbs, totalUnits: total,
                                     firstUnits: first, reason: reason, loopRecommendation: loopRecommendation,
                                     faceIDReasons: faceID)
        // (V104) La recommandation de Loop ne se refait pas pour d'autres glucides : si elle plafonne la dose, pas de base.
        if total > 0, total == uncapped, let insulinOnBoard {
            let usable = freshGlucose(glucose, glucoseDate, now).flatMap { $0.isFinite ? $0 : nil }
            plan.basis = AnnouncedMealBasis(carbs: carbs, carbRatio: carbRatio, glucose: usable,
                                            target: target.flatMap { $0.isFinite ? $0 : nil },
                                            sensitivity: sensitivity.isFinite ? sensitivity : 0,
                                            insulinOnBoard: insulinOnBoard,
                                            share: type == .apero || type == .gouter ? share : 1)
        }
        return plan
    }

    // MARK: - Outils

    private static func freshGlucose(_ glucose: Double?, _ date: Date?, _ now: Date) -> Double? {
        isFresh(date, now: now) ? glucose : nil
    }

    private static func isFresh(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        let age = now.timeIntervalSince(date)
        // Datée de plus de 60 s dans le futur : horloge douteuse, pas fraîche.
        return age >= -60 && age <= glucoseFreshness
    }

    /// Habitude des moments donnés dont l'heure habituelle est la plus proche de `now` (tour de minuit compris).
    /// Les habitudes du type de jour courant sont préférées.
    private static func nearest(in moments: [MealMoment], habits: [MealHabit], now: Date,
                                timeZone: TimeZone) -> MealHabit? {
        let candidates = habits.filter { moments.contains($0.moment) }
        let today = DayKind.of(now, timeZone: timeZone)
        let preferred = candidates.filter { $0.dayKind == today }
        let pool = preferred.isEmpty ? candidates : preferred

        return pool.min {
            timeOfDayDistance($0, now: now, timeZone: timeZone) < timeOfDayDistance($1, now: now, timeZone: timeZone)
        }
    }

    /// Écart en minutes entre l'heure habituelle de l'habitude et l'heure de `now` (tour de minuit compris).
    private static func timeOfDayDistance(_ habit: MealHabit, now: Date, timeZone: TimeZone) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let nowMinutes = Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        let minutes = Double((habit.usualStart.hour ?? 0) * 60 + (habit.usualStart.minute ?? 0))
        let gap = abs(minutes - nowMinutes)
        return min(gap, 1440 - gap)
    }

    /// Nombre à la française (virgule), `places` décimales au plus, zéros de fin retirés.
    private static func decimal(_ value: Double, _ places: Int) -> String {
        var text = String(format: "%.\(places)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text.replacingOccurrences(of: ".", with: ",")
    }
}

// MARK: - Réglages et journal

/// Réglages de « Je mange », dans `announced-meal-settings.json` à côté du choix de détecteur.
/// Absent ou illisible : valeurs par défaut. À modifier seulement après Face ID (l'interface s'en charge).
public final class AnnouncedMealSettingsStore: @unchecked Sendable {
    public static var defaultURL: URL {
        MealDetectorChoiceStore.defaultURL.deletingLastPathComponent()
            .appendingPathComponent("announced-meal-settings.json")
    }

    public let fileURL: URL
    public init(fileURL: URL = AnnouncedMealSettingsStore.defaultURL) { self.fileURL = fileURL }

    public var settings: AnnouncedMealSettings {
        guard let data = try? Data(contentsOf: fileURL),
              let read = try? JSONDecoder().decode(AnnouncedMealSettings.self, from: data) else { return .default }
        return read.clamped()
    }

    public func set(_ settings: AnnouncedMealSettings) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(settings.clamped()).write(to: fileURL, options: .atomic)
    }
}

/// Une partie de dose d'un repas annoncé (v98) : l'écran Bolus, ou une partie automatique.
public struct AnnouncedMealPart: Codable, Equatable, Sendable {
    public var date: Date
    public var units: Double
    public var automatic: Bool

    public init(date: Date, units: Double, automatic: Bool) {
        self.date = date
        self.units = units
        self.automatic = automatic
    }
}

/// Une annonce de repas, pour le suivi.
public struct AnnouncedMealEntry: Codable, Equatable, Sendable {
    public var date: Date
    public var type: AnnouncedMealType
    public var carbs: Double
    public var totalUnits: Double
    public var proposedFirst: Double
    public var sentFirst: Double?
    public var carbEntryID: UUID?
    public var riseGlucose: Double?
    /// v98 : champs facultatifs, absents des anciens journaux.
    public var parts: [AnnouncedMealPart]?
    public var riseSeenAt: Date?
    public var endedAt: Date?
    public var endReason: String?
    public var totalSent: Double?
    /// Glucides de la saisie détaillée qui a repris le repas (tâche 4).
    public var enteredCarbs: Double?
    /// V106 lot F : « repas habituel » dont la quantité a été retenue à l'écran. Glucides que la V105 aurait inscrits
    /// (estimation basse multipliée par la taille réglée), gardés pour les habitudes (`MealRecord.habitCarbs`).
    /// Absent des anciens journaux et des autres types.
    public var habitCarbs: Double?

    public init(date: Date, type: AnnouncedMealType, carbs: Double, totalUnits: Double, proposedFirst: Double,
                sentFirst: Double? = nil, carbEntryID: UUID? = nil, riseGlucose: Double? = nil,
                habitCarbs: Double? = nil) {
        self.date = date
        self.type = type
        self.carbs = carbs
        self.totalUnits = totalUnits
        self.proposedFirst = proposedFirst
        self.sentFirst = sentFirst
        self.carbEntryID = carbEntryID
        self.riseGlucose = riseGlucose
        self.habitCarbs = habitCarbs
    }
}

/// Journal des annonces (`announced-meals.json`), purgé à 365 jours à chaque ajout.
public final class AnnouncedMealJournal: @unchecked Sendable {
    public static let retention: TimeInterval = 365 * 86400
    public static var defaultURL: URL {
        MealDetectorChoiceStore.defaultURL.deletingLastPathComponent().appendingPathComponent("announced-meals.json")
    }
    public static let shared = AnnouncedMealJournal()

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = AnnouncedMealJournal.defaultURL) { self.fileURL = fileURL }

    /// nil : fichier présent mais illisible (il n'est alors jamais remplacé par une liste vide).
    private func loadIfReadable() -> [AnnouncedMealEntry]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode([AnnouncedMealEntry].self, from: data)
    }

    private func load() -> [AnnouncedMealEntry] { loadIfReadable() ?? [] }

    private func save(_ entries: [AnnouncedMealEntry]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
            return true
        } catch { return false }
    }

    /// Faux : rien n'est inscrit (journal illisible ou écriture refusée).
    @discardableResult
    public func append(_ entry: AnnouncedMealEntry, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var entries = loadIfReadable() else { return false }
        entries.append(entry)
        let limit = now.addingTimeInterval(-AnnouncedMealJournal.retention)
        return save(entries.filter { $0.date >= limit })
    }

    /// Modifie l'entrée identifiée par sa date.
    @discardableResult
    public func update(id: Date, _ change: (inout AnnouncedMealEntry) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var entries = loadIfReadable(), let index = entries.firstIndex(where: { $0.date == id }) else { return false }
        change(&entries[index])
        return save(entries)
    }

    public func entries(since: Date) -> [AnnouncedMealEntry] {
        lock.lock(); defer { lock.unlock() }
        return load().filter { $0.date >= since }.sorted { $0.date < $1.date }
    }

    /// Dernier apéro annoncé ; une date dans le futur (horloge douteuse) est ignorée.
    public func lastApero(now: Date) -> Date? {
        entries(since: .distantPast).filter { $0.type == .apero && $0.date <= now }.map(\.date).max()
    }

    public var lastApero: Date? { lastApero(now: Date()) }
}

// MARK: - Reprise du repas automatique (spec 6.3 à 6.7)

/// Ce que Loop fait après le premier geste de « Je mange ».
public enum AnnouncedTakeover: Equatable, Sendable {
    /// Nouvel épisode de repas automatique ; `closedExisting` : un repas automatique en cours est clos sans notification.
    case start(AutoMealEpisode, closedExisting: Bool)
    /// Aucune suite automatique (raison pour le journal).
    case nothing(String)
    /// La nuit : aucune suite, l'utilisateur en est averti.
    /// Épisode clos à garder (nil : données insuffisantes).
    case nightNotice(AutoMealEpisode?)
}

public extension AnnouncedMeal {
    /// Un repas automatique terminé depuis moins de 15 min est le même repas : ce qu'il a envoyé est déduit. La boucle
    /// peut l'avoir clos pendant l'écran Bolus de l'annonce (bolus ou glucides vus), avant `takeOver`.
    static let takeoverGrace: TimeInterval = 15 * 60
    /// « Je ne mange pas / plus tard » : conseil de sucre si la prévision sans repas passe sous ce seuil dans les 4 h.
    static let notEatenLowGlucose = 70.0
    static let notEatenHorizon: TimeInterval = 4 * 3600
    static let nightNoticeText = "La nuit, rien ne part seul. Saisis ton repas dans Gluciprote : la dose est recalculée et le complément part."
    static let sugarAdviceText = "Ta glycémie pourrait descendre sous 70 : prends du sucre si besoin."
    /// Fin d'un repas annoncé arrêté par l'utilisateur : rien ne repart d'ici, il faut refaire « Je mange ».
    static let notEatenStoppedText = "Plus rien ne sera envoyé pour ce repas. Si tu manges finalement, touche « Je mange » à nouveau."

    /// Le reste du repas peut-il encore partir (« Je vais manger », « Envoyer le reste ») ? Non pour un repas annoncé
    /// arrêté par « Je ne mange pas / plus tard » : ses glucides ont été supprimés, l'utilisateur a dit ne pas manger.
    /// Repas automatique sans annonce : toujours vrai (comportement inchangé ; les autres conditions restent à l'appelant).
    static func isResumable(_ episode: AutoMealEpisode) -> Bool {
        !(episode.announcedType != nil && episode.endReason == .userStopped)
    }

    /// Décision de reprise après le premier geste (`sentFirst` : dose envoyée par l'écran Bolus). Ne lève aucun verrou :
    /// chaque partie suivante repasse par tous les contrôles du repas automatique avant d'être envoyée.
    /// - Parameter carbsSaved: l'écran Bolus a enregistré les glucides de l'annonce. Faux (écran annulé) : rien.
    ///   Vrai avec `sentFirst` = 0 (première dose retenue par le plancher de 90) : la suite démarre quand même, tout le
    ///   total part à la montée (spec 5.2, 6.1 : « ce que le plancher a retenu part ensuite automatiquement »).
    /// - Parameter senderReady: Loop sait envoyer une partie (fermée) ; en semi-fermée chaque partie est proposée.
    /// - Parameter firstDoseKnown: la dose réelle du premier geste est connue (données de la pompe récentes). Faux :
    ///   `sentFirst` vaut 0 faute de mieux, une suite pourrait doubler la dose : rien.
    /// - Parameter recentUserBolus: bolus de l'utilisateur des 90 min avant l'annonce (`recentUserBolus(existing:…)`),
    ///   déduits du total : la suite ne dépasse jamais total − ces bolus − premier geste − repas automatique repris.
    ///   nil ou illisible : rien (dans le doute).
    static func takeOver(existing: AutoMealEpisode?, type: AnnouncedMealType, plan: AnnouncedMealPlan, sentFirst: Double,
                         carbsSaved: Bool, firstDoseKnown: Bool, recentUserBolus: Double?, glucose: Double?, mode: LoopMode,
                         pumpPiloted: Bool, senderReady: Bool, carbEntryID: UUID?, now: Date, timeZone: TimeZone,
                         id: UUID = UUID(), userBolusSinceStart: Double? = nil) -> AnnouncedTakeover {
        guard carbsSaved else { return .nothing("écran Bolus annulé") }
        guard firstDoseKnown else { return .nothing("dose du premier geste inconnue (données de la pompe anciennes)") }
        guard sentFirst.isFinite, sentFirst >= 0 else { return .nothing("dose du premier geste illisible") }
        guard mode != .open else { return .nothing("boucle ouverte") }
        guard pumpPiloted else { return .nothing("pompe non pilotée par Loop") }
        // La nuit, aucune suite ne part seule ; le repas est gardé, clos, pour qu'une vraie saisie le reprenne.
        let night = NightWindow.contains(now, timeZone: timeZone)
        func unavailable(_ why: String) -> AnnouncedTakeover { night ? .nightNotice(nil) : .nothing(why) }
        guard mode == .semiClosed || senderReady else { return unavailable("Loop ne sait pas envoyer la suite") }
        guard let glucose, glucose.isFinite else { return unavailable("glycémie inconnue") }
        guard plan.totalUnits.isFinite, plan.totalUnits > 0 else { return unavailable("aucune dose estimée") }
        guard let recentUserBolus, recentUserBolus.isFinite else { return unavailable("bolus récents illisibles") }

        // Repas automatique en cours, ou terminé depuis moins de 15 min (date de fin dans le futur comprise : dans le
        // doute, même repas) : ce qu'il a envoyé est déduit.
        var already = 0.0
        let closedExisting = existing?.isActive == true
        if let taken = takenOverEpisode(existing, now: now) {
            guard taken.sentUnits.isFinite else { return unavailable("repas automatique en cours illisible") }
            already = max(0, taken.sentUnits)
        }

        // Bolus faits à la main juste avant : retirés du total (la première dose en tient déjà compte, inchangée).
        let total = max(0, min(plan.totalUnits, BolusCeiling.limit) - max(0, recentUserBolus))

        // Décision de conception : la dose prévue est le total estimé, ou la recommandation de Loop affichée sur l'écran
        // Bolus (« Bolus recommandé ») si elle est plus basse : elle déduit l'insuline active et tient compte de la
        // glycémie. Toute cette dose injectée à l'écran (ou plus) : il ne reste rien, aucun complément n'est demandé
        // (l'épisode se termine « complet » à l'étape suivante). Recommandation nulle ou absente : seul le total compte.
        var planned = total
        if let reco = plan.loopRecommendation, reco.isFinite, reco > 0 { planned = min(planned, reco) }
        var episode = AutoMealEpisode(id: id, moment: plan.moment, mealTime: now, start: now,
                                      estimatedUnits: planned, baselineGlucose: glucose)
        episode.sentUnits = already + sentFirst
        // R8a : le premier geste est connu ; une reprise ne rend pas connu un ancien total illisible.
        if let taken = takenOverEpisode(existing, now: now) {
            episode.deliveredUnits = taken.deliveredUnits.map { $0 + sentFirst }
        } else {
            episode.deliveredUnits = sentFirst
        }
        episode.takenOverUnits = already > 0 ? already : nil
        if let taken = takenOverEpisode(existing, now: now) {
            carryEntries(from: taken, into: &episode, userBolusSinceStart: userBolusSinceStart)
        }
        if sentFirst > 0 {
            episode.parts = 1
            // Le premier geste vient de partir : la partie suivante attend 15 min, comme après tout envoi.
            episode.lastSend = now
        } else {
            // Aucune dose au premier geste : la première partie part dès que la montée est confirmée.
            episode.parts = 0
            episode.lastSend = nil
        }
        episode.announcedType = type
        episode.carbEntryID = carbEntryID
        if var basis = plan.basis {
            basis.userBolus = max(0, recentUserBolus)
            episode.announcedBasis = basis
        }
        episode.window = type.hasSecondWave ? secondWaveWindow : nil
        if night {
            episode.ended = now
            episode.endReason = .windowOver
            return .nightNotice(episode)
        }
        return .start(episode, closedExisting: closedExisting)
    }

    /// saisie A, « Je mange », saisie B : la dose de B se calcule sur A + B, depuis le vrai début du repas.
    /// Sans cette base, l'insuline active de départ contiendrait les parts déjà envoyées, déduites une seconde fois.
    /// `userBolusSinceStart` : bolus de l'utilisateur depuis ce début, déduits aussi ; nil (illisible) : la base n'est pas
    /// reprise, le calcul reste prudent.
    static func carryEntries(from taken: AutoMealEpisode, into episode: inout AutoMealEpisode, userBolusSinceStart: Double?) {
        let dates = (taken.carriedMealDates ?? []) + (taken.enteredMealDates ?? [])
        let keys = (taken.carriedMealKeys ?? []) + [taken.enteredMealID].compactMap { $0 }
        episode.carriedMealDates = dates.isEmpty ? nil : dates
        episode.carriedMealKeys = keys.isEmpty ? nil : keys
        guard let startIOB = taken.startInsulinOnBoard, startIOB.isFinite,
              let manual = userBolusSinceStart, manual.isFinite, manual >= 0 else { return }
        episode.startInsulinOnBoard = max(0, startIOB) + manual
        episode.entryStartGlucose = taken.entryStartGlucose ?? taken.baselineGlucose
    }

    /// Bolus de l'utilisateur entre le début du repas repris et l'annonce (parts de Loop retirées). nil : illisible.
    static func userBolusSinceStart(existing: AutoMealEpisode?, announcedAt: Date, now: Date,
                                    read: (_ since: Date, _ until: Date) -> Double?) -> Double? {
        guard let taken = takenOverEpisode(existing, now: now), taken.sentUnits.isFinite,
              let given = read(min(taken.start.addingTimeInterval(-60), announcedAt), announcedAt), given.isFinite else { return nil }
        // Les unités elles-mêmes reprises d'un épisode antérieur sont parties avant ce début.
        return max(0, given - max(0, taken.sentUnits - (taken.takenOverUnits ?? 0)))
    }

    /// Repas automatique repris par une annonce : en cours, ou terminé depuis moins de 15 min (fin datée dans le futur
    /// comprise).
    static func takenOverEpisode(_ existing: AutoMealEpisode?, now: Date) -> AutoMealEpisode? {
        guard let existing else { return nil }
        if existing.isActive { return existing }
        return existing.ended.map({ now.timeIntervalSince($0) < takeoverGrace }) == true ? existing : nil
    }

    /// Bolus de l'utilisateur des 90 min avant l'annonce (`announcedAt` : avant l'ouverture de l'écran Bolus, donc sans
    /// le premier geste). Les parties d'un repas automatique repris sont retirées : elles sont déjà déduites par
    /// `sentUnits`. `read(since, until)` : bolus datés dans ]since, until] ; nil : illisible, le résultat aussi.
    static func recentUserBolus(existing: AutoMealEpisode?, announcedAt: Date, now: Date,
                                read: (_ since: Date, _ until: Date) -> Double?) -> Double? {
        let windowStart = announcedAt.addingTimeInterval(-AutoMealDosing.recentWindow)
        func valid(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? max(0, $0) : nil } }
        guard let taken = takenOverEpisode(existing, now: now) else {
            return valid(read(windowStart, announcedAt))
        }
        guard taken.sentUnits.isFinite else { return nil }
        // Ses parties sont toutes après son départ (− 60 s) : avant, tout est manuel ; après, manuel = lu − envoyé.
        let episodeFrom = min(taken.start.addingTimeInterval(-60), announcedAt)
        var before = 0.0
        if episodeFrom > windowStart {
            guard let value = valid(read(windowStart, episodeFrom)) else { return nil }
            before = value
        }
        guard let during = valid(read(episodeFrom, announcedAt)) else { return nil }
        return before + max(0, during - max(0, taken.sentUnits))
    }

    /// « Je ne mange pas » possible ? Tout repas en cours ; un repas annoncé terminé sans montée (« aucune montée », ou
    /// fenêtre finie sans montée vue, par exemple à minuit) depuis moins de 3 h : ses glucides sont encore dans Loop.
    static func canCancel(_ episode: AutoMealEpisode, now: Date) -> Bool {
        if episode.isActive { return true }
        guard episode.announcedType != nil, let ended = episode.ended else { return false }
        let noRise = episode.endReason == .noRise || (episode.endReason == .windowOver && !episode.riseSeen)
        return noRise && now.timeIntervalSince(ended) < cancelAfterEnd
    }

    /// Délai pendant lequel un repas annoncé terminé sans montée peut encore être annulé.
    static let cancelAfterEnd: TimeInterval = 3 * 3600
    /// Après une annonce, le repas habituel (rappel de Gluciprote) ne démarre ni ne propose rien pendant 3 h.
    static let habitualMealBlock: TimeInterval = 3 * 3600
    /// Pendant « Je mange » (écran des types puis écran Bolus), aucune partie automatique ne part ; 30 min au plus.
    static let announcementHold: TimeInterval = 30 * 60

    /// Une annonce enregistrée (glucides enregistrés, première dose connue, même 0) de moins de 3 h, tous types : le repas
    /// habituel est déjà couvert. Une date dans le futur compte (dans le doute, bloqué).
    static func blocksHabitualMeal(entries: [AnnouncedMealEntry], now: Date) -> Bool {
        entries.contains { $0.sentFirst != nil && now.timeIntervalSince($0.date) < habitualMealBlock }
    }

    /// « Je mange » en cours depuis `announcingSince` : les parties automatiques attendent (30 min au plus ; une date dans
    /// le futur suspend).
    static func suspendsAutoSend(announcingSince: Date?, now: Date) -> Bool {
        guard let announcingSince else { return false }
        return now.timeIntervalSince(announcingSince) < announcementHold
    }

    /// Notification au départ d'un repas annoncé, avec le bouton « Je ne mange pas / plus tard ».
    /// Glucides déjà couverts par la dose injectée (décision de conception) : part de la dose prévue × glucides du repas,
    /// jamais plus que le repas. Dose prévue nulle ou valeur illisible : 0 (dans le doute, rien n'est dit couvert).
    public static func coveredCarbs(carbs: Double, sent: Double, planned: Double) -> Double {
        guard carbs.isFinite, carbs > 0, sent.isFinite, sent > 0, planned.isFinite, planned > 0 else { return 0 }
        return carbs * min(1, sent / planned)
    }

    /// - Parameters carbs, covered: glucides du repas et part couverte par `sentFirst` (`coveredCarbs`) ; nil : non dit.
    static func startNoticeText(sentFirst: Double, remaining: Double, carbs: Double? = nil, covered: Double? = nil) -> String {
        let nothingLeft = remaining < CorrectionPolicy.pumpStep
        var first = sentFirst > 0 ? "\(LoopActions.number(sentFirst)) U envoyés. " : ""
        if sentFirst > 0, let carbs, carbs > 0, let covered {
            first = nothingLeft
                ? "\(LoopActions.number(sentFirst)) U couvrent les \(LoopActions.number(carbs.rounded())) g du repas. "
                : "\(LoopActions.number(sentFirst)) U couvrent ≈ \(LoopActions.number(covered.rounded())) g sur \(LoopActions.number(carbs.rounded())) g. "
        }
        let rest = nothingLeft
            ? "Rien de plus ne sera envoyé. "
            : "La suite (≈ \(LoopActions.number(remaining)) U) partira si ta glycémie monte. "
        return first + rest + "Si tu ne manges pas, touche « Je ne mange pas / plus tard »."
    }

    /// Repas annoncé sans montée dans l'heure : bouton « Je ne mange pas » seulement (pas de reprise d'ici).
    static func noRiseText(sent: Double) -> String {
        "\(LoopActions.number(sent)) U envoyés, mais ta glycémie ne monte pas depuis 1 h. Si tu ne manges pas, "
            + "touche « Je ne mange pas » : Loop retire les glucides du repas."
    }

    static let alreadyAnnouncedText = "Repas déjà annoncé avec « Je mange » : Loop n'envoie rien de plus pour ce repas."
    static let nightEndText = "Nuit : la suite n'est pas envoyée (verrou de nuit)."
    static let unknownDoseText = "Données de la pompe incomplètes : la suite n'est pas envoyée. Refais un bolus si besoin."

    /// Repas saisi à ignorer par la règle « repas saisi » : pour un épisode annoncé, celui de l'annonce elle-même
    /// (daté au plus 60 s après le départ).
    static func ignoresMeal(_ mealDate: Date, episode: AutoMealEpisode) -> Bool {
        episode.announcedType != nil && mealDate <= episode.start.addingTimeInterval(60)
    }

    /// « Je ne mange pas / plus tard » : la prévision sans repas peut-elle passer sous 70 dans les 4 h ? Vrai si l'une des
    /// prévisions y passe, ou si aucune n'a de point (dans le doute, conseil).
    static func mayGoLow(forecasts: [[GlucosePoint]?], now: Date) -> Bool {
        let horizon = now.addingTimeInterval(notEatenHorizon)
        let values = forecasts.compactMap { $0 }.flatMap { $0 }
            .filter { $0.date > now && $0.date <= horizon }.map(\.mgdl)
        guard !values.isEmpty else { return true }
        return values.contains { !$0.isFinite || $0 < notEatenLowGlucose }
    }
}

// MARK: - Apéro ou goûter (spec 5.2, 6.8)

public extension AnnouncedMeal {
    /// Question « Apéro ou goûter ? » : pas plus d'une fois par 90 min, ni dans les 90 min après une annonce.
    static let snackQuestionSpacing: TimeInterval = 90 * 60
    /// Alerte après un apéro : prévision regardée sur 60 min, alerte répétée au plus toutes les 30 min.
    static let aperoAlertHorizon: TimeInterval = 60 * 60
    static let aperoAlertSpacing: TimeInterval = 30 * 60
    /// Le premier point de la prévision de Loop est la dernière glycémie, qui peut dater de 5 min.
    static let aperoAlertLookBack: TimeInterval = 5 * 60

    static let snackQuestionTitle = "Ta glycémie monte hors repas"
    static let snackQuestionBody = "Apéro ou goûter ?"
    static let snackNeitherLabel = "Ni l'un ni l'autre"
    static let aperoAlertText = "Après l'apéro, ta glycémie pourrait passer sous 80 dans l'heure. Prends du sucre si besoin."

    /// Poser la question « Apéro ou goûter ? » : seulement sur l'alerte « montée hors des heures habituelles », de jour,
    /// sans repas automatique en cours, pas déjà posée ni repas annoncé dans les 90 min (une date dans le futur compte
    /// comme récente : dans le doute, on ne repose pas la question).
    static func shouldAskSnack(alert: MealAlert?, now: Date, timeZone: TimeZone, autoMealActive: Bool,
                               lastAsked: Date?, lastAnnounced: Date?) -> Bool {
        guard alert == .unusualTime else { return false }
        guard !NightWindow.contains(now, timeZone: timeZone), !autoMealActive else { return false }
        if let lastAsked, now.timeIntervalSince(lastAsked) < snackQuestionSpacing { return false }
        if let lastAnnounced, now.timeIntervalSince(lastAnnounced) < snackQuestionSpacing { return false }
        return true
    }

    /// Alerte après un apéro : apéro annoncé il y a moins de 6 h (daté dans le futur : ignoré) et une valeur prévue
    /// dans les 60 min sous 80 (une valeur illisible compte : dans le doute, alerte).
    static func aperoAlertNeeded(predicted: [GlucosePoint], now: Date, lastApero: Date?) -> Bool {
        guard let lastApero, lastApero <= now, now.timeIntervalSince(lastApero) < aperoWatch else { return false }
        let from = now.addingTimeInterval(-aperoAlertLookBack)
        let horizon = now.addingTimeInterval(aperoAlertHorizon)
        return predicted.contains { $0.date >= from && $0.date <= horizon && (!$0.mgdl.isFinite || $0.mgdl < aperoAlertGlucose) }
    }
}
