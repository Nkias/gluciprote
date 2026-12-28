import Foundation

/// Données partagées entre Gluciprote et Loop sur le même iPhone.
///
/// Les deux apps sont signées par la même équipe et ont accès au même App Group : elles lisent et
/// écrivent un seul fichier. Chacune le relit en revenant au premier plan et avant ses mises à jour
/// en arrière-plan (`reloadIfChanged`). À la première ouverture, les données propres à l'app sont
/// réunies avec celles du fichier partagé, sans doublons.
extension Store {
    /// App Group de Loop, aussi déclaré dans `glucoprot/xcode/Gluciprote.entitlements` ; suit l'équipe Apple (`AppGroup`).
    static let appGroup = AppGroup.identifier

    /// nil si l'app n'a pas accès à l'espace partagé (version Swift Playgrounds).
    static var sharedURL: URL? {
        // Sous Library : seul endroit de l'espace partagé que `devicectl` peut lire depuis le Mac.
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Application Support/Glucoprot", isDirectory: true)
            .appendingPathComponent("glucoprot.json")
    }

    /// Vrai dans l'app Gluciprote, faux dans Loop.
    static var isStandaloneApp: Bool { Bundle.main.bundleIdentifier == "fr.webup.glucoprot" }

    static var fileDate: Date? {
        // Le journal d'ajouts (`AppendJournal`) compte : l'autre app y ajoute des glycémies sans toucher au fichier.
        [fileURL, journalURL].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }.max()
    }

    /// Relit le fichier si l'autre app l'a modifié depuis notre dernier passage.
    func reloadIfChanged() {
        // Fichier illisible au lancement : `save` le réunit avec la mémoire au lieu de la remplacer.
        if unreadFile { return save() }
        guard let date = Self.fileDate, date > lastSync ?? .distantPast,
              let snapshot = Self.loadSnapshot()
        else { return }
        apply(snapshot)
        lastSync = date
        purgeExpiredDrafts()
    }

    /// Sort du fichier principal les photos encore incluses, sans recompression (V104). Sans effet au passage suivant.
    /// Jamais appelée depuis `save()`.
    func movePlatePhotosOut() {
        guard !unreadFile else { return }
        let updated = PlatePhotoFiles.migrated(meals, main: Self.fileURL)
        if updated != meals { meals = updated } // le didSet enregistre
    }

    /// Remplace les données en mémoire, sans réécrire le fichier.
    func apply(_ snapshot: Snapshot) {
        isReloading = true
        defer { isReloading = false }
        // Seules les données qui changent sont affectées : chaque affectation relance écrans et tâches.
        update(\.foods, DefaultFoods.corrected(snapshot.foods))
        update(\.meals, snapshot.meals)
        update(\.settings, snapshot.settings)
        update(\.templates, snapshot.templates)
        // Brouillons supprimés ou validés ici, encore dans le fichier : écartés (`DraftDeletions`).
        let deletedDrafts = DraftDeletions.ids
        update(\.drafts, snapshot.drafts.filter { !deletedDrafts.contains($0.id) })
        update(\.mealModels, snapshot.mealModels.filter { !deletedDrafts.contains($0.id) })
        update(\.glucoseReadings, snapshot.resolvedReadings.sortedByDate)
        update(\.basalOverrides, snapshot.basalOverrides)
        update(\.lipidResults, snapshot.lipidResults)
        update(\.penBasals, snapshot.penBasals)
        // Pesées supprimées ici, encore dans un fichier écrit avant : écartées (`WeightDeletions`).
        let deleted = WeightDeletions.ids
        update(\.weights, snapshot.weights.filter { !deleted.contains($0.id) })
        // Prévisions supprimées ici, encore dans le fichier : écartées de même (`ForecastDeletions`).
        let deletedForecasts = ForecastDeletions.ids
        update(\.forecastJournal, snapshot.forecastJournal.filter { !deletedForecasts.contains($0.id) })
        update(\.sleepNights, snapshot.sleepNights)
        // Le poids des réglages suit la dernière pesée, même si le fichier a des réglages en retard.
        if let latest = WeightTrend.latest(weights), latest.kg != settings.weightKg {
            settings.weightKg = latest.kg
        }
    }

    private func update<Value: Equatable>(_ path: ReferenceWritableKeyPath<Store, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    /// Une seule fois par app : réunit ses données propres avec le fichier partagé. Les réglages
    /// et les aliments de Gluciprote l'emportent, que l'app soit ouverte avant ou après Loop.
    /// Le fichier propre n'est plus utilisé mais reste en place : une version sans espace partagé
    /// (Swift Playgrounds) le retrouve tel qu'il était.
    static func prepareSharedFile() {
        let flag = StorageKeys.sharedFileMerged
        let manager = FileManager.default
        guard let shared = sharedURL, !UserDefaults.standard.bool(forKey: flag) else { return }
        try? manager.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Repère posé seulement après la réussite : un échec est retenté au lancement suivant.
        func done() { UserDefaults.standard.set(true, forKey: flag) }

        let local = localURL
        guard manager.fileExists(atPath: local.path) else { return done() }
        if !manager.fileExists(atPath: shared.path) {
            if (try? manager.copyItem(at: local, to: shared)) != nil { done() }
        } else {
            let decoder = JSONDecoder()
            guard let mine = (try? Data(contentsOf: local)).flatMap({ try? decoder.decode(Snapshot.self, from: $0) }) else { return }
            // Copie du fichier partagé avant la fusion, pour pouvoir revenir en arrière.
            let before = shared.deletingPathExtension().appendingPathExtension("avant-fusion.json")
            try? manager.removeItem(at: before)
            try? manager.copyItem(at: shared, to: before)
            // Fichier partagé illisible : jamais remplacé par le nôtre.
            guard let theirs = (try? Data(contentsOf: shared)).flatMap({ try? decoder.decode(Snapshot.self, from: $0) }) else { return }
            let deleted = LoopMealLog.deletedMeals
            let merged = isStandaloneApp ? Snapshot.merged(mine, theirs, deletedMeals: deleted)
                : Snapshot.merged(theirs, mine, deletedMeals: deleted)
            guard let data = try? JSONEncoder().encode(merged), (try? data.write(to: shared, options: .atomic)) != nil else { return }
            done()
        }
    }
}

extension Store.Snapshot {
    /// Réunit deux jeux de données sans doublons. `primary` l'emporte : réglages, aliments de même nom,
    /// et tout élément présent des deux côtés. `deletedMeals` (`LoopMealLog.deletedMeals`) : repas supprimés,
    /// jamais repris de `secondary`, sinon une suppression faite ici serait annulée par le fichier de l'autre app.
    /// `deletedWeights` (`WeightDeletions.ids`) : pesées supprimées, écartées des deux côtés (l'autre app peut
    /// encore l'avoir en mémoire). `settings.weightKg` reprend la dernière pesée réunie. `deletedForecasts`
    /// (`ForecastDeletions.ids`) : prévisions supprimées, écartées des deux côtés ; sinon la plus récente l'emporte.
    /// `deletedDrafts` (`DraftDeletions.ids`) : brouillons supprimés ou validés, écartés des deux côtés.
    static func merged(_ primary: Self, _ secondary: Self, deletedMeals: Set<UUID> = [], deletedWeights: Set<UUID> = [],
                       deletedForecasts: Set<UUID> = [], deletedDrafts: Set<UUID> = []) -> Self {
        // Les aliments d'origine ont un identifiant différent dans chaque app : on les reconnaît au nom.
        let primaryFoods = Dictionary(primary.foods.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        let addedFoods = secondary.foods.filter { primaryFoods[$0.name.lowercased()] == nil }
        let foodIDs = Dictionary(secondary.foods.map { ($0.id, primaryFoods[$0.name.lowercased()] ?? $0.id) }, uniquingKeysWith: { first, _ in first })

        // Même repas : même identifiant (restauré d'une même sauvegarde), ou saisi deux fois
        // (à 5 min près, mêmes glucides).
        let mealIDs = Set(primary.meals.map(\.id))
        let byDate = primary.meals.sorted { $0.date < $1.date }
        let addedMeals = secondary.meals.filter { meal in
            guard !deletedMeals.contains(meal.id), !mealIDs.contains(meal.id) else { return false }
            // Dichotomie : seuls les repas à moins de 5 min sont comparés.
            let from = meal.date.addingTimeInterval(-5 * 60), to = meal.date.addingTimeInterval(5 * 60)
            var low = 0, high = byDate.count
            while low < high {
                let middle = (low + high) / 2
                if byDate[middle].date <= from { low = middle + 1 } else { high = middle }
            }
            while low < byDate.count, byDate[low].date < to {
                if abs(byDate[low].carbs - meal.carbs) < 0.5 { return false }
                low += 1
            }
            return true
        }

        let addedTemplates = secondary.templates
            .filter { template in !primary.templates.contains { $0.id == template.id || ($0.name == template.name && $0.kind == template.kind) } }
            .map { template in
                var template = template
                template.entries = template.entries.compactMap { entry in
                    foodIDs[entry.foodID].map { MealTemplate.Entry(foodID: $0, quantity: entry.quantity, mode: entry.mode) }
                }
                return template
            }

        func remapped(_ entries: [MealTemplate.Entry]) -> [MealTemplate.Entry] {
            entries.compactMap { entry in
                foodIDs[entry.foodID].map { MealTemplate.Entry(foodID: $0, quantity: entry.quantity, mode: entry.mode) }
            }
        }
        let primaryDrafts = primary.drafts.filter { !deletedDrafts.contains($0.id) }
        let addedDrafts = secondary.drafts
            .filter { draft in !deletedDrafts.contains(draft.id) && !primaryDrafts.contains { $0.id == draft.id } }
            .map { draft in
                var draft = draft
                draft.entries = remapped(draft.entries)
                return draft
            }
        let addedModels = secondary.mealModels
            .filter { model in !deletedDrafts.contains(model.id) && !primary.mealModels.contains { $0.id == model.id } }
            .map { model in
                var model = model
                model.slots = model.slots.map { slot in
                    var slot = slot
                    slot.options = remapped(slot.options)
                    if let index = slot.defaultIndex, !slot.options.indices.contains(index) { slot.defaultIndex = nil }
                    return slot
                }
                model.extras = remapped(model.extras)
                return model
            }

        // Une mesure par minute et par type (capteur ou saisie).
        func key(_ reading: GlucoseReading) -> String {
            "\(reading.source.isSensor)-\(Int(reading.date.timeIntervalSince1970 / 60))"
        }
        let primaryReadings = primary.resolvedReadings
        let knownReadings = Set(primaryReadings.map(key))
        let addedReadings = secondary.resolvedReadings.filter { !knownReadings.contains(key($0)) }

        let overrideIDs = Set(primary.basalOverrides.map(\.id))
        let overridesByStart = Dictionary(grouping: primary.basalOverrides, by: \.start)
        let addedOverrides = secondary.basalOverrides.filter { override in
            !overrideIDs.contains(override.id) && overridesByStart[override.start]?.contains { $0.kind == override.kind } != true
        }
        let penIDs = Set(primary.penBasals.map(\.id))
        let addedPens = secondary.penBasals.filter { !penIDs.contains($0.id) }
        // Même jour : un seul appel au calendrier par élément.
        let calendar = Calendar.current
        let lipidIDs = Set(primary.lipidResults.map(\.id))
        let lipidDays = Set(primary.lipidResults.map { calendar.startOfDay(for: $0.date) })
        let addedLipids = secondary.lipidResults.filter { result in
            !lipidIDs.contains(result.id) && !lipidDays.contains(calendar.startOfDay(for: result.date))
        }
        // Une pesée par jour au plus.
        let primaryWeights = primary.weights.filter { !deletedWeights.contains($0.id) }
        let weightIDs = Set(primaryWeights.map(\.id))
        let weightDays = Set(primaryWeights.map { calendar.startOfDay(for: $0.date) })
        let addedWeights = secondary.weights.filter { entry in
            !deletedWeights.contains(entry.id) && !weightIDs.contains(entry.id)
                && !weightDays.contains(calendar.startOfDay(for: entry.date))
        }

        return Self(
            foods: primary.foods + addedFoods,
            meals: (primary.meals + addedMeals).sorted { $0.date < $1.date },
            settings: primary.settings,
            templates: primary.templates + addedTemplates,
            glucoseReadings: (primaryReadings + addedReadings).sorted { $0.date < $1.date },
            basalOverrides: primary.basalOverrides + addedOverrides,
            lipidResults: primary.lipidResults + addedLipids,
            penBasals: (primary.penBasals + addedPens).sorted { $0.date < $1.date },
            weights: (primaryWeights + addedWeights).sorted { $0.date < $1.date },
            forecastJournal: ForecastJournal.merged(primary.forecastJournal, secondary.forecastJournal, deleted: deletedForecasts),
            drafts: (primaryDrafts + addedDrafts).sorted { $0.createdAt < $1.createdAt },
            mealModels: primary.mealModels.filter { !deletedDrafts.contains($0.id) } + addedModels,
            // Nuits myAir : réunies jour par jour, celles de `primary` l'emportent.
            sleepNights: SleepNights.merged(secondary.sleepNights, primary.sleepNights)
        ).syncingLatestWeight()
    }

    /// `settings.weightKg` = poids de la dernière pesée ; sans pesée, il ne change pas.
    func syncingLatestWeight() -> Self {
        var snapshot = self
        if let latest = WeightTrend.latest(weights) { snapshot.settings.weightKg = latest.kg }
        return snapshot
    }
}

/// Pesées supprimées par la personne (Suivi), gardées dans l'App Group comme les repas supprimés
/// (`LoopMealLog.deletedMealsByID`) : la fusion avec le fichier de l'autre app ne les fait pas revenir.
/// Retirées des pesées, elles ne sont plus dans les records : le registre les supprime aussi de Santé.
enum WeightDeletions {
    /// Bien plus long que les 5 min entre deux écritures de Loop : un fichier ou une app restée en arrière-plan.
    static let retention: TimeInterval = 90 * 86_400

    private static let key = StorageKeys.deletedWeights
    private static let suiteName = Store.appGroup

    /// Identifiant → date de suppression.
    static var byID: [UUID: Date] {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: key),
                  let deleted = try? JSONDecoder().decode([UUID: Date].self, from: data) else { return [:] }
            return deleted
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: key)
        }
    }

    static var ids: Set<UUID> { Set(byID.keys) }

    static func markDeleted(_ ids: Set<UUID>, now: Date = .now) {
        byID = marking(ids, in: byID, now: now)
    }

    /// Pesée restaurée d'une sauvegarde : elle n'est plus supprimée.
    static func unmark(_ ids: Set<UUID>) {
        let current = byID
        let kept = current.filter { !ids.contains($0.key) }
        if kept.count != current.count { byID = kept }
    }

    /// Ajoute les suppressions et oublie celles de plus de 90 jours.
    static func marking(_ ids: Set<UUID>, in current: [UUID: Date], now: Date, retention: TimeInterval = retention) -> [UUID: Date] {
        var marked = current.filter { now.timeIntervalSince($0.value) <= retention }
        for id in ids { marked[id] = now }
        return marked
    }
}
