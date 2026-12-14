//
//  ReservoirCheckPlanner.swift
//  LoopV4Kit
//
//  Contrôle du réservoir 15 min après chaque bolus (v98) : QUAND contrôler et AVEC QUELLES lectures. Le calcul de
//  l'écart est dans `ReservoirCheck.afterBolus` (R3) ; ici, le choix des lectures, le regroupement des bolus rapprochés
//  et la mémoire des contrôles déjà faits (jamais deux alertes sur le même bolus, même après un relancement de l'app).
//
//  Règles :
//  - des bolus dont chacun commence moins de 15 min après la fin du précédent forment UN seul contrôle (fenêtre
//    commune) ; clé = début du premier bolus ;
//  - lectures : le réservoir de certaines pompes (Medtrum) n'a pas de date propre. Une observation n'est donc
//    enregistrée que quand la VALEUR change, datée de l'instant de la boucle où le changement est vu pour la première
//    fois (incertitude jusqu'à environ 5 min, la durée entre deux boucles) ; tant que la valeur reste la même,
//    seule la date de la dernière confirmation avance (`confirmedUntil`) ;
//  - lecture d'avant : la dernière observation datée du premier bolus ou avant ; elle compte à la date où la valeur a
//    été vue pour la dernière fois (au plus 15 min avant le bolus) ;
//  - lecture d'après : la première observation à 15 min ou plus après la fin du dernier bolus dont la valeur DIFFÈRE
//    de celle observée à la fin du bolus ; sans changement, le contrôle attend, puis est abandonné (60 min) ;
//  - tout bolus compté par Loop dans la fenêtre entre dans le compté, déclaré compris (c'est ce qui révèle un
//    doublon) ; un bolus encore en cours ou sans rapport avec le groupe dans la fenêtre rend le contrôle ambigu ;
//  - la basale comptée doit couvrir la fenêtre (95 % au moins), sinon pas de contrôle ;
//  - cas douteux : le contrôle est abandonné sans notification (réglé, jamais refait) ; `Plan.note` donne la raison,
//    que l'appelant écrit dans son log ;
//  - une dose DÉCLARÉE (saisie à la main) ne forme pas de groupe et ne fait pas abandonner : datée dans la fenêtre,
//    elle entre dans le compté (c'est exactement un doublon qu'on veut voir) ;
//  - chaîne de bolus (micro-bolus enchaînés) de plus de 45 min : abandon accepté, la fenêtre de 60 min entre les
//    deux lectures ne la couvre plus ;
//  - un contrôle déjà réglé est reconnu par son INTERVALLE (début, fin), pas par une clé exacte : un début recalé à la
//    réconciliation des doses, ou un premier bolus sorti de la fenêtre lue, ne relance jamais le contrôle.
//

import Foundation

public enum ReservoirCheckPlanner {
    /// Bolus compté par Loop (déclaré ou non).
    public struct Bolus: Equatable, Sendable {
        public var start: Date
        public var end: Date
        public var units: Double
        /// Saisi à la main dans Loop (déclaré) : compté, mais jamais une borne de groupe ni une cause d'abandon.
        public var declared: Bool

        public init(start: Date, end: Date, units: Double, declared: Bool = false) {
            self.start = start
            self.end = end
            self.units = units
            self.declared = declared
        }
    }

    /// Morceau de basale comptée par Loop (basale programmée, temporaire ou coupure à 0).
    public struct BasalSegment: Equatable, Sendable {
        public var start: Date
        public var end: Date
        public var unitsPerHour: Double

        public init(start: Date, end: Date, unitsPerHour: Double) {
            self.start = start
            self.end = end
            self.unitsPerHour = unitsPerHour
        }
    }

    /// Un contrôle à régler : `discrepancy` nil = rien à signaler ou contrôle abandonné.
    public struct Plan: Equatable, Sendable {
        public var key: String
        /// Intervalle (début du premier bolus, fin du dernier) : ce qui est mémorisé comme réglé.
        public var start: Date
        public var end: Date
        public var discrepancy: ReservoirCheck.Discrepancy?
        /// Raison de l'abandon (pour le log) ; nil : contrôle mené à son terme.
        public var note: String?
    }

    /// Valeur du réservoir observée : `date` = première observation de cette valeur, `confirmedUntil` = dernière
    /// observation de la même valeur (jamais avant `date`).
    public struct Observation: Equatable, Sendable {
        public var date: Date
        public var units: Double
        public var confirmedUntil: Date

        public init(date: Date, units: Double, confirmedUntil: Date? = nil) {
            self.date = date
            self.units = units
            self.confirmedUntil = max(date, confirmedUntil ?? date)
        }
    }

    /// Deux valeurs du réservoir plus proches que cela sont la même (relevés au dixième ou au vingtième d'unité).
    static let valueTolerance = 0.001

    /// Longueur maximale d'un groupe de bolus (début du premier, fin du dernier).
    public static let maxGroupLength: TimeInterval = 45 * 60

    /// Délai entre la fin du dernier bolus et la lecture d'après.
    public static let delay: TimeInterval = 15 * 60
    /// Part minimale de la fenêtre couverte par la basale comptée.
    public static let basalCoverage = 0.95

    /// Contrôles à faire maintenant. Un contrôle pas encore dû, ou qui attend une lecture encore possible, n'est pas
    /// rendu (rien n'est réglé). `settled` : clés déjà réglées. Résultat trié par date de bolus.
    public static func plans(boluses: [Bolus], basal: [BasalSegment], readings: [Observation],
                             settled: [DateInterval], now: Date) -> [Plan] {
        let valid = boluses.filter { $0.units.isFinite && $0.units > 0 && $0.end >= $0.start }.sorted { $0.start < $1.start }
        let pump = valid.filter { !$0.declared }
        let points = readings.filter { $0.units.isFinite && $0.units >= 0 }.sorted { $0.date < $1.date }
        var result: [Plan] = []
        for group in groups(pump) {
            let key = Self.key(start: group.start)
            guard !settled.contains(where: { $0.start <= group.end && $0.end >= group.start }) else { continue }
            let due = group.end.addingTimeInterval(delay)
            guard now >= due else { continue }
            func abandon(_ note: String) {
                result.append(Plan(key: key, start: group.start, end: group.end, discrepancy: nil, note: note))
            }
            guard group.end.timeIntervalSince(group.start) <= maxGroupLength else {
                abandon("chaîne de bolus de plus de 45 min")
                continue
            }
            // Lecture d'avant : dernière valeur observée avant le bolus, comptée à sa dernière confirmation (au plus
            // 15 min avant le premier bolus, jamais après son début).
            guard let beforeObservation = points.last(where: { $0.date <= group.start }),
                  group.start.timeIntervalSince(min(beforeObservation.confirmedUntil, group.start))
                      <= ReservoirCheck.leadTolerance else {
                abandon("pas de lecture du réservoir dans les 15 min avant le bolus")   // aucune ne viendra plus
                continue
            }
            let before = ReservoirCheck.Reading(date: min(beforeObservation.confirmedUntil, group.start),
                                                units: beforeObservation.units)
            // Valeur observée à la fin du dernier bolus : la lecture d'après doit en différer.
            let endValue = points.last(where: { $0.date <= group.end })?.units ?? beforeObservation.units
            guard let afterObservation = points.first(where: {
                $0.date >= due && $0.date <= now && abs($0.units - endValue) > valueTolerance
            }) else {
                // Pas de valeur nouvelle depuis la fin du bolus : on attend, tant que la fenêtre de 60 min le permet.
                if now.timeIntervalSince(before.date) > ReservoirCheck.bolusWindow {
                    abandon("pas de nouvelle valeur du réservoir 15 min après le bolus, fenêtre de 60 min dépassée")
                }
                continue
            }
            let after = ReservoirCheck.Reading(date: afterObservation.date, units: afterObservation.units)
            guard after.date.timeIntervalSince(before.date) <= ReservoirCheck.bolusWindow else {
                abandon("lecture d'après trop tardive, fenêtre de 60 min dépassée")
                continue
            }
            // Un bolus de la pompe hors du groupe qui a commencé dans la fenêtre : insuline à moitié comptée, rien à
            // conclure. Une dose déclarée, elle, entre dans le compté.
            let stray = pump.contains { $0.start > group.end && $0.start <= after.date }
            let counted = valid.filter { $0.start >= before.date && $0.start <= after.date }
            guard !stray, counted.allSatisfy({ $0.end <= after.date }) else {
                abandon("autre bolus de la pompe ou bolus en cours dans la fenêtre")
                continue
            }
            guard let basalUnits = basalUnits(basal, from: before.date, to: after.date) else {
                abandon("basale comptée incomplète sur la fenêtre")
                continue
            }
            let discrepancy = ReservoirCheck.afterBolus(
                counted: counted.reduce(0) { $0 + $1.units }, basalUnits: basalUnits,
                bolusStart: group.start, bolusEnd: group.end, before: before, after: after)
            result.append(Plan(key: key, start: group.start, end: group.end, discrepancy: discrepancy, note: nil))
        }
        return result
    }

    /// Clé d'un contrôle : début du premier bolus du groupe, à la seconde.
    public static func key(start: Date) -> String { "bolus-\(Int(start.timeIntervalSince1970))" }

    struct Group { var start: Date; var end: Date }

    /// Bolus triés par début : un bolus qui commence moins de 15 min après la fin du groupe en cours le rejoint.
    static func groups(_ sorted: [Bolus]) -> [Group] {
        var groups: [Group] = []
        for bolus in sorted {
            if var last = groups.last, bolus.start <= last.end.addingTimeInterval(delay) {
                last.end = max(last.end, bolus.end)
                groups[groups.count - 1] = last
            } else {
                groups.append(Group(start: bolus.start, end: bolus.end))
            }
        }
        return groups
    }

    /// Basale comptée entre deux dates ; nil si les morceaux ne couvrent pas assez la fenêtre. Un morceau qui en
    /// recouvre un autre ne compte que pour le premier (la plus ancienne date de début gagne).
    static func basalUnits(_ segments: [BasalSegment], from start: Date, to end: Date) -> Double? {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return nil }
        var cursor = start
        var units = 0.0
        var covered = 0.0
        for segment in segments.filter({ $0.unitsPerHour.isFinite && $0.unitsPerHour >= 0 }).sorted(by: { $0.start < $1.start }) {
            let from = max(segment.start, cursor)
            let to = min(segment.end, end)
            guard to > from else { continue }
            units += segment.unitsPerHour * to.timeIntervalSince(from) / 3600
            covered += to.timeIntervalSince(from)
            cursor = to
        }
        return covered / total >= basalCoverage ? units : nil
    }
}

/// Lectures du réservoir de la pompe et contrôles déjà réglés, gardés dans les réglages partagés de l'App Group
/// (survivent à un relancement de l'app). Lectures : 4 h au plus, 100 au plus. Contrôles : intervalle (début, fin)
/// de chaque groupe réglé, purgé après 7 jours (profondeur relue du journal des doses).
public final class ReservoirCheckStore: @unchecked Sendable {
    public static let readingsKey = "loopv4.reservoirObservations"
    public static let settledKey = "loopv4.reservoirChecksSettledIntervals"
    static let readingsKeep: TimeInterval = 4 * 3600
    static let settledKeep: TimeInterval = 7 * 86400

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    public var readings: [ReservoirCheckPlanner.Observation] {
        guard let data = defaults.data(forKey: Self.readingsKey),
              let list = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        return list.map { ReservoirCheckPlanner.Observation(date: $0.date, units: $0.units, confirmedUntil: $0.confirmedUntil) }
    }

    /// Une valeur observée à `date`. Même valeur que la dernière : seule sa confirmation avance. Valeur différente :
    /// nouvelle observation, sauf si elle est plus ancienne que la dernière (relue d'une ancienne source, jamais un retour en
    /// arrière). Les anciennes sont purgées.
    public func observe(units: Double, at date: Date, now: Date) {
        guard units.isFinite, units >= 0, date <= now.addingTimeInterval(60) else { return }
        var list = readings.filter { now.timeIntervalSince($0.date) <= Self.readingsKeep }
        if let last = list.last {
            if abs(last.units - units) <= ReservoirCheckPlanner.valueTolerance {
                list[list.count - 1].confirmedUntil = max(last.confirmedUntil, date)
            } else if date > last.confirmedUntil {
                list.append(ReservoirCheckPlanner.Observation(date: date, units: units))
            }
        } else {
            list.append(ReservoirCheckPlanner.Observation(date: date, units: units))
        }
        if list.count > 100 { list.removeFirst(list.count - 100) }
        let stored = list.map { Stored(date: $0.date, units: $0.units, confirmedUntil: $0.confirmedUntil) }
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.readingsKey) }
    }

    public var settled: [DateInterval] { settledRecords.map { DateInterval(start: $0.start, end: $0.end) } }

    /// Contrôle réglé (fait, ou abandonné) : plus jamais refait ni annoncé, tout groupe qui recouvre cet intervalle
    /// est considéré comme réglé.
    public func settle(start: Date, end: Date, now: Date) {
        var records = settledRecords.filter { now.timeIntervalSince($0.end) <= Self.settledKeep }
        records.append(Interval(start: start, end: max(start, end)))
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.settledKey) }
    }

    private var settledRecords: [Interval] {
        guard let data = defaults.data(forKey: Self.settledKey),
              let list = try? JSONDecoder().decode([Interval].self, from: data) else { return [] }
        return list
    }

    private struct Interval: Codable {
        var start: Date
        var end: Date
    }

    private struct Stored: Codable {
        var date: Date
        var units: Double
        var confirmedUntil: Date
    }
}
