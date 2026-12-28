import Foundation

// Diagnostic du débrief (contrôle de qualité des données) : ce dont Claude a besoin pour comprendre la journée au
// lieu de deviner. Fonctions pures, calculées à partir du journal, des entrées des boucles (veille à lendemain) et des
// réglages ; une seule source pour le rapport de 22 h et l'export pour un chat. Rien n'est envoyé à la pompe et
// rien ici ne change une décision : les seuils lus sont ceux du moteur (verrous, détection), jamais recopiés.
// - Chaque repas saisi, repéré ou non, avec son statut et sa raison (pente, seuil, fenêtre, verrous, trous).
// - Légende des verrous V1 à V10 et, pour chaque boucle verrouillée, la valeur mesurée contre le seuil.
// - Montées de plus de 40 mg/dL en 60 min, trace de la détection boucle par boucle, montées sans repas saisi.
// - Trous de capteur et de boucles, heures habituelles des repas, règle du petit-déjeuner manuel.
// - Effet de chaque correction récente sur le rejeu (un paramètre sans effet est dit tel quel).
// - Contrôles en tête (OK, KO, NON MESURÉ, INFO) ; un KO demande à Claude de ne proposer aucune correction.

public struct DebriefDiagnostics: Encodable, Equatable, Sendable {
    /// Contrôle de qualité. KO : Claude doit le signaler en tête et répondre {"changes":[]} ; NON MESURÉ (donnée
    /// absente) et INFO ne bloquent pas.
    public struct Check: Encodable, Equatable, Sendable {
        public enum State: String, Encodable, Sendable {
            case ok = "OK", ko = "KO", unmeasured = "NON MESURÉ", info = "INFO"
        }
        public var name: String
        public var state: State
        public var detail: String
        public var ok: Bool { state == .ok }
    }

    public enum MealStatus: String, Encodable, Equatable, Sendable {
        case detected = "repéré"
        case missed = "manqué"
        case unanalysable = "non analysable"
    }

    /// Repas saisi par l'utilisateur (Gluciprote), qu'il ait été repéré ou non.
    public struct EnteredMeal: Encodable, Equatable, Sendable {
        public var moment: String
        public var time: String
        public var enteredCarbs: Double
        /// Estimation basse des glucides de l'habitude de ce moment (le fantôme n'a pas d'estimation haute).
        public var ghostLowEstimate: Double?
        /// Insuline réellement délivrée de 30 min avant à 60 min après la saisie, en U.
        public var realUnits: Double
        public var status: MealStatus
        public var reason: String
        /// Repéré : retard de la détection (min, négatif = en avance) et erreur de glucides (estimé − saisi).
        public var detectionDelayMinutes: Double?
        public var carbError: Double?
        /// Manqué : plus forte pente sur 15 min dans ± 60 min, son heure, le seuil appliqué à cette boucle.
        public var maxSlope15: Double?
        public var maxSlopeTime: String?
        public var threshold: Double?
        public var thresholdParameter: String?
        public var inUsualWindow: Bool?
        /// Heure habituelle du moment ce jour-là (décalage réglable appliqué).
        public var usualTime: String?
        public var locks: [String]
    }

    public struct FalseDetection: Encodable, Equatable, Sendable {
        public var time: String
        public var estimatedCarbs: Double
    }

    /// Verrou : ce qu'il bloque et quand il se déclenche (valeurs lues dans `SafetyLocks`).
    public struct LockInfo: Encodable, Equatable, Sendable {
        public var code: String
        public var name: String
        public var blocks: String
        public var trigger: String
    }

    /// Un verrou actif à une boucle : valeur mesurée contre le seuil.
    public struct LockedLoop: Encodable, Equatable, Sendable {
        public var time: String
        public var code: String
        public var measured: String
        public var threshold: String
        /// Valeur absente : entrée de la boucle non enregistrée, le verrou n'est pas documenté.
        public var documented: Bool
    }

    /// Plage continue d'un même verrou (boucles à moins de 15 min d'écart).
    public struct LockPeriod: Encodable, Equatable, Sendable {
        public var code: String
        public var from: String
        public var to: String
        public var loops: Int
        public var measured: String
    }

    /// Détection à une boucle : pente sur 15 min, seuil appliqué, fenêtre habituelle, résultat.
    public struct LoopTrace: Encodable, Equatable, Sendable {
        public var time: String
        public var glucose: Double?
        public var slope15: Double?
        public var threshold: Double
        public var inUsualWindow: Bool
        public var locks: [String]
        public var result: String
        /// Montée confirmée selon la règle du moteur (seuil, fenêtre, glycémie > 140 hors fenêtre).
        public var confirmed: Bool
        /// Boucle dans la fenêtre du petit-déjeuner manuel : raison de la règle.
        public var manualBreakfast: String?
        /// Faux si le moteur n'a pas évalué les repas (journal illisible ou non enregistré).
        public var evaluated: Bool
    }

    /// Montée de plus de 40 mg/dL en 60 min.
    public struct Rise: Encodable, Equatable, Sendable {
        public var from: String
        public var to: String
        public var fromGlucose: Double
        public var toGlucose: Double
        /// Repas saisi d'1 h avant le début de la montée jusqu'à son pic.
        public var enteredMeal: String?
        public var result: String
        public var loops: [LoopTrace]
    }

    public struct Gap: Encodable, Equatable, Sendable {
        /// « capteur » (aucune glycémie) ou « boucles » (aucune décision du fantôme).
        public var kind: String
        public var from: String
        public var to: String
        public var minutes: Double
    }

    public struct UsualTime: Encodable, Equatable, Sendable {
        public var moment: String
        public var dayKind: String
        /// Heure habituelle, décalage `usualStartOffset` appliqué.
        public var time: String
        public var offsetMinutes: Double
        public var window: String
        public var knownMeals: Int
        public var insufficientHistory: Bool
        public var lowCarbs: Double
        public var usualRise: Double
    }

    public struct ManualBreakfast: Encodable, Equatable, Sendable {
        public var applies: Bool
        public var reason: String?
        /// Vrai si la règle s'applique : ni pré-bolus, ni détection, ni dose pour le petit-déjeuner.
        public var disablesDetection: Bool
        public var manualMoments: [String]
        public var window: String?
    }

    public struct ReplayEffect: Encodable, Equatable, Sendable {
        public var date: String
        public var changes: String
        public var accepted: Bool
        public var queued: Bool? = nil
        public var changedLoops: Int?
        public var extraGhostUnits: Double?
        /// Vrai si le rejeu est insensible (mesuré, ou déduit d'un temps dans la cible identique).
        public var noEffect: Bool
        public var effect: String
    }

    public var checks: [Check]
    public var loops: Int
    public var expectedLoops: Int
    public var enteredMeals: [EnteredMeal]
    public var falseDetections: [FalseDetection]
    public var lockLegend: [LockInfo]
    public var lockPeriods: [LockPeriod]
    public var lockedLoops: [LockedLoop]
    public var rises: [Rise]
    public var gaps: [Gap]
    public var usualTimes: [UsualTime]
    public var manualBreakfast: ManualBreakfast
    public var replayEffects: [ReplayEffect]

    /// Un contrôle est KO : Claude doit répondre {"changes":[]}.
    public var blockingFailure: Bool { checks.contains { $0.state == .ko } }

    /// JSON de l'export : sans le détail boucle par boucle des verrous (les plages suffisent, le fichier reste
    /// lisible dans un chat).
    enum CodingKeys: String, CodingKey {
        case checks, loops, expectedLoops, enteredMeals, falseDetections, lockLegend, lockPeriods, rises, gaps,
             usualTimes, manualBreakfast, replayEffects
    }

    // MARK: - Valeurs

    static let riseDelta = 40.0               // mg/dL…
    static let riseMinutes = 60.0             // … en 60 min
    static let gapMinutes = 30.0              // trou signalé au-delà
    static let lockPeriodGap = 15.0           // min : deux boucles verrouillées plus espacées = deux plages
    static let realDoseBefore = 30.0          // min : insuline réelle comptée autour d'un repas saisi
    static let realDoseAfter = 60.0
    static let maxUndocumentedShare = 0.05    // boucles verrouillées sans valeur mesurée tolérées
    static let recentReplayHours = 26.0       // correction sans effet : bloque le débrief suivant seulement

    /// Légende des verrous, seuils lus dans `SafetyLocks`.
    static var legend: [LockInfo] {
        func n(_ v: Double) -> String { MealReview.number(v) }
        let all = "toute dose automatique (correction et repas) et l'ouverture d'un nouvel épisode de repas"
        return [
            LockInfo(code: "V1", name: "glycémie basse", blocks: all,
                     trigger: "dernière glycémie < \(n(SafetyLocks.lowGlucoseLimit)) mg/dL"),
            LockInfo(code: "V2", name: "prévision basse", blocks: all,
                     trigger: "minimum prévu sur 3 h (Loop ou Gluciprote) < \(n(SafetyLocks.lowPredictionLimit)) mg/dL"),
            LockInfo(code: "V3", name: "baisse rapide", blocks: all,
                     trigger: "pente sur 15 min < \(n(SafetyLocks.fallingLimit)) mg/dL/min"),
            LockInfo(code: "V4", name: "insuline active élevée", blocks: all,
                     trigger: "insuline active > \(n(SafetyLocks.highIOBLimit)) U (en mode fantôme : celle des seules doses du fantôme)"),
            LockInfo(code: "V5", name: "glycémie ancienne", blocks: all,
                     trigger: "dernière mesure il y a plus de \(n(SafetyLocks.staleMinutes)) min, ou aucune"),
            LockInfo(code: "V6", name: "capteur douteux", blocks: all,
                     trigger: "mesure non fiable (saisie, LO/HI, session), saut > \(n(SafetyLocks.sensorJump)) mg/dL entre deux mesures à 7 min au plus (15 dernières min) ou donnée non finie"),
            LockInfo(code: "V7", name: "pompe incertaine", blocks: all,
                     trigger: "pompe injoignable, bolus en cours, ou réservoir inconnu (aucune lecture de moins d'1 h) ou < "
                        + "\(n(SafetyLocks.reservoirLimit)) U ; pompe simulée (PDM) : Loop fixe joignable et réservoir 100 U"),
            LockInfo(code: "V8", name: "activité", blocks: all, trigger: "préréglage Activité en cours"),
            LockInfo(code: "V9", name: "nuit", blocks: all, trigger: "heure locale entre 0 h et 6 h"),
            LockInfo(code: "V10", name: "alcool (supprimé le 05/12/2026)", blocks: all,
                     trigger: "ne bloque plus rien ; seulement dans les journaux d'avant le 05/12/2026"),
        ]
    }
}
