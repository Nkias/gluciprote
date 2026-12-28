//
//  DeclaredRemovalLedger.swift
//  LoopV4Kit
//
//  Mémoire des retraits de doses déclarées (v98) : qui est réglé, combien d'essais ont échoué. Gardée dans les
//  réglages partagés de l'App Group pour qu'un relancement de l'app ne refasse ni essais ni alertes. Purgée au-delà
//  de la fenêtre de suppression du journal (20 h) : une dose plus vieille n'est de toute façon plus candidate.
//

import Foundation

public final class DeclaredRemovalLedger: @unchecked Sendable {
    public static let key = "loopv4.declaredRemovalLedger"
    /// Essais au plus par dose, au total.
    public static let maxAttempts = 3

    struct Record: Codable, Equatable {
        var entryDate: Date
        var failures: Int
        var settled: Bool
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    private func load() -> [String: Record] {
        guard let data = defaults.data(forKey: Self.key),
              let records = try? JSONDecoder().decode([String: Record].self, from: data) else { return [:] }
        return records
    }

    private func save(_ records: [String: Record], now: Date) {
        let kept = records.filter { now.timeIntervalSince($0.value.entryDate) < InsulinLogRow.bolusDeletionWindow + 3600 }
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: Self.key) }
    }

    /// Dose réglée (retirée, absente, jamais retirable, ou trois essais échoués) : plus d'essai ni d'alerte.
    public func isSettled(_ id: String) -> Bool { load()[id]?.settled == true }

    /// Retrait abandonné après trois échecs (V104) : réglée ne suffit pas, une dose retirée ou absente l'est aussi.
    public func hasGivenUp(_ id: String) -> Bool { (load()[id]?.failures ?? 0) >= Self.maxAttempts }

    public func settle(_ id: String, entryDate: Date, now: Date) {
        var records = load()
        var record = records[id] ?? Record(entryDate: entryDate, failures: 0, settled: false)
        record.settled = true
        records[id] = record
        save(records, now: now)
    }

    /// Note un échec ; renvoie le nombre d'échecs et vrai s'il s'agit du dernier essai (la dose est alors réglée).
    public func recordFailure(_ id: String, entryDate: Date, now: Date) -> (count: Int, final: Bool) {
        var records = load()
        var record = records[id] ?? Record(entryDate: entryDate, failures: 0, settled: false)
        record.failures += 1
        let final = record.failures >= Self.maxAttempts
        record.settled = final
        records[id] = record
        save(records, now: now)
        return (record.failures, final)
    }
}
