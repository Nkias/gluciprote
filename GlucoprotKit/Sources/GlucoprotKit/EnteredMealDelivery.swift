import SwiftUI

/// Le délai appartient à l'app : quitter l'écran Repas ne le recrée pas.
@MainActor @Observable
final class EnteredMealDelivery {
    static let shared = EnteredMealDelivery()
    var seconds: Int?
    var units = 0.0
    var message: String?
    var asksSecondMeal = false
    private var task: Task<Void, Never>?
    @ObservationIgnored private var takeoverTask: Task<Void, Never>?
    private var secondMeal: (() -> Void)?

    /// R10 : demande persistée pendant le délai, reprise si l'app est relancée (moins de 90 s) ou refusée (plus).
    struct Pending: Codable, Equatable {
        var mealID: UUID
        var units: Double
        var carbs: Double
        var foodType: String
        var mealDate: Date
        var startedAt: Date
        /// Vrai : l'utilisateur a indiqué la dose lui-même, elle part entière et jamais recalculée par Loop.
        var unitsIndicated = false
    }
    private static let pendingKey = "glucoprot.enteredMeal.pending"
    static var persisted: Pending? {
        get { UserDefaults.standard.data(forKey: pendingKey).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: pendingKey) }
            else { UserDefaults.standard.removeObject(forKey: pendingKey) }
        }
    }
    /// Point 65 : dose mise en attente par Loop pendant un bolus en cours. Les glucides sont déjà dans Loop (jamais renvoyés) ;
    /// la dose recalculée est confirmée après un second compte à rebours de 12 s annulable.
    struct Held: Codable, Equatable {
        var mealID: UUID
        var foodType: String
        var since: Date
        var unitsIndicated = false
    }
    private static let heldKey = "glucoprot.enteredMeal.held"
    static var held: Held? {
        get { UserDefaults.standard.data(forKey: heldKey).flatMap { try? JSONDecoder().decode(Held.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: heldKey) }
            else { UserDefaults.standard.removeObject(forKey: heldKey) }
        }
    }
    /// Second repas : le repas reste dans `LoopMealLog` (glucides retenus) jusqu'à la réponse ou à cette échéance.
    private static let secondMealDeadlineKey = "glucoprot.enteredMeal.secondMealDeadline"
    private static let secondMealIDKey = "glucoprot.enteredMeal.secondMealID"
    static var secondMealDeadline: Date? {
        get { UserDefaults.standard.object(forKey: secondMealDeadlineKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: secondMealDeadlineKey) }
    }
    static var secondMealID: UUID? {
        get { UserDefaults.standard.string(forKey: secondMealIDKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: secondMealIDKey) }
    }
    /// V104 : repas dont le bolus duo ou carré est en train d'être lancé. Clé à part de `Pending` : une V103 réinstallée
    /// reprendrait un `Pending` en envoyant toute la dose d'un coup.
    private static let splitLaunchKey = "glucoprot.enteredMeal.splitLaunch"
    static var splitLaunch: UUID? {
        get { UserDefaults.standard.string(forKey: splitLaunchKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: splitLaunchKey) }
    }
    @ObservationIgnored var splitLaunchRunning = false
    /// V104 : second repas dont l'écran Bolus est ouvert. App fermée pendant ce temps : ses glucides restaient retenus pour toujours.
    private static let secondMealScreenKey = "glucoprot.enteredMeal.secondMealScreen"
    static var secondMealScreen: UUID? {
        get { UserDefaults.standard.string(forKey: secondMealScreenKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: secondMealScreenKey) }
    }
    @ObservationIgnored private var secondMealScreenOpen = false
    @ObservationIgnored private var secondMealTask: Task<Void, Never>?
    @ObservationIgnored private var pendingMealID: UUID?
    @ObservationIgnored private weak var storeRef: Store?

    func cancel() {
        task?.cancel()
        task = nil
        seconds = nil
        // Après relance de l'app, l'identifiant vient de la demande persistée.
        let id = pendingMealID ?? Self.persisted?.mealID
        bridgeRef?.enteredMealCountdown(began: false)
        pendingMealID = nil
        Self.persisted = nil
        // Annulation : aucune insuline, les glucides partent dans Loop (reprise, bolus 0).
        guard let id else {
            message = "Dose annulée, rien n'a été envoyé"
            return
        }
        // Après relance, la référence au magasin manque : celui de l'app prend le relais. Sans aucun magasin, le repas
        // sort quand même du journal, sinon ses glucides resteraient retenus pour toujours.
        guard let store = storeRef ?? Glucoprot.shared?.store else {
            EnteredMealCarbs.release(id)
            message = "Dose annulée, rien n'a été envoyé"
            return
        }
        resolveNoDose(.cancelled, mealID: id, store: store)
    }

    /// Issue sans dose : la politique décide si les glucides partent tout de suite (reprise des repas, bolus 0)
    /// ou restent retenus dans l'attente de la réponse « second repas ».
    private func resolveNoDose(_ outcome: EnteredMealPolicy.NoDoseOutcome, mealID: UUID, store: Store,
                               reason: String? = nil) {
        // Dose en attente (point 65) : les glucides sont déjà dans Loop, ils ne repartent jamais (pas de double comptage).
        if Self.held?.mealID == mealID { return finishHeldNoDose(mealID, store: store) }
        switch EnteredMealPolicy.carbsDecision(for: outcome, now: .now) {
        case .sendCarbsNow:
            Self.secondMealDeadline = nil
            Self.secondMealID = nil
            secondMealTask?.cancel()
            secondMealTask = nil
            // Marqué loopDoseCancelled : la reprise envoie ce repas avec un bolus de 0, jamais d'insuline.
            store.markLoopDoseCancelled(mealID)
            message = EnteredMealPolicy.noInsulinText(reason: reason)
            Task { @MainActor in await Glucoprot.shared?.importMealsNow() }
        case .waitForAnswer(let deadline):
            store.markLoopDoseCancelled(mealID, releaseCarbs: false)
            Self.secondMealID = mealID
            Self.secondMealDeadline = deadline
            armSecondMealTimeout(deadline: deadline)
        }
    }

    /// Fin sans dose d'une dose mise en attente : Loop l'abandonne, le repas est marqué « dose annulée », aucun envoi de glucides.
    private func finishHeldNoDose(_ mealID: UUID, store: Store, text: String? = nil) {
        Self.held = nil
        bridgeRef?.cancelHeldEnteredMeal(requestID: mealID)
        if let index = store.meals.firstIndex(where: { $0.id == mealID }) { store.meals[index].loopDoseCancelled = true }
        message = text ?? EnteredMealPolicy.noInsulinCarbsInLoopText
    }

    /// Point 65, à chaque changement côté Loop : la dose recalculée est prête, relance du compte à rebours existant de 12 s
    /// (même code que la saisie) ; l'attente a disparu, aucune dose.
    func checkHeldMeal(bridge: GlucoprotLoopBridge, store: Store) {
        guard let held = Self.held, pendingMealID == nil, seconds == nil, task == nil else { return }
        bridgeRef = bridge
        storeRef = store
        guard let meal = store.meals.first(where: { $0.id == held.mealID }) else {
            Self.held = nil
            bridge.cancelHeldEnteredMeal(requestID: held.mealID)
            return
        }
        switch bridge.heldEnteredMeal(requestID: held.mealID) {
        case .waiting: return
        case .ready(let units):
            start(meal: meal, units: units, carbs: meal.carbs, foodType: held.foodType, bridge: bridge, store: store,
                  unitsIndicated: held.unitsIndicated)
        case .admitted: Self.held = nil
        case .gone: finishHeldNoDose(held.mealID, store: store)
        case .abandoned(let reason): finishHeldNoDose(held.mealID, store: store, text: EnteredMealPolicy.noInsulinText(reason: reason))
        }
    }

    private func armSecondMealTimeout(deadline: Date) {
        secondMealTask?.cancel()
        secondMealTask = Task { @MainActor in
            while !Task.isCancelled {
                if EnteredMealPolicy.isSecondMealTimedOut(deadline: deadline, now: .now) {
                    finishSecondMeal(.secondMealTimeout)
                    return
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
    }

    /// « Non » ou délai écoulé : le repas est retiré de `LoopMealLog`, ses glucides partent (bolus 0).
    private func finishSecondMeal(_ outcome: EnteredMealPolicy.NoDoseOutcome) {
        asksSecondMeal = false
        secondMeal = nil
        guard let id = Self.secondMealID, let store = storeRef else { return }
        resolveNoDose(outcome, mealID: id, store: store)
    }
    @ObservationIgnored private var bridgeRef: GlucoprotLoopBridge?

    func answerSecondMeal(_ yes: Bool) {
        asksSecondMeal = false
        let action = secondMeal
        secondMeal = nil
        if yes {
            // Chemin actuel inchangé : la dose passe par l'écran Bolus (Face ID), le repas reste inscrit.
            if action != nil {
                Self.secondMealScreen = Self.secondMealID
                secondMealScreenOpen = true
            }
            Self.secondMealDeadline = nil
            Self.secondMealID = nil
            secondMealTask?.cancel()
            secondMealTask = nil
            action?()
        } else {
            finishSecondMeal(.secondMealNo)
        }
    }

    /// Relancement de l'app : une demande persistée est reprise si elle a moins de 90 s, sinon rien ne part.
    func resumePending(bridge: GlucoprotLoopBridge, store: Store) {
        bridgeRef = bridge
        // V104 : app fermée pendant le lancement d'un duo ou d'un carré. `didBecomeActive` peut aussi tomber pendant un
        // lancement en cours : on n'y touche pas.
        if !splitLaunchRunning, let id = Self.splitLaunch {
            Self.splitLaunch = nil
            if store.meals.contains(where: { $0.id == id }) {
                store.markLoopDoseCancelled(id)
                message = "L'app a été fermée pendant le lancement du bolus duo ou carré : rien de plus ne partira. Vérifie la dose partie avant d'en refaire une."
                Task { @MainActor in await Glucoprot.shared?.importMealsNow() }
            }
        }
        // V104 : app fermée pendant l'écran Bolus du second repas. La reprise retrouve les glucides déjà écrits, sinon les écrit.
        if !secondMealScreenOpen, let id = Self.secondMealScreen {
            Self.secondMealScreen = nil
            if store.meals.contains(where: { $0.id == id }) {
                store.markLoopDoseCancelled(id)
                message = "L'app a été fermée pendant l'écran Bolus du second repas. Glucides enregistrés dans Loop ; vérifie la dose partie avant d'en refaire une."
                Task { @MainActor in await Glucoprot.shared?.importMealsNow() }
            }
        }
        // Second repas laissé sans réponse : échéance relue (l'app a pu être fermée), sinon minuteur réarmé.
        if let deadline = Self.secondMealDeadline, let id = Self.secondMealID {
            storeRef = store
            if !store.meals.contains(where: { $0.id == id }) {
                Self.secondMealDeadline = nil
                Self.secondMealID = nil
            } else if EnteredMealPolicy.isSecondMealTimedOut(deadline: deadline, now: .now) {
                finishSecondMeal(.secondMealTimeout)
            } else if secondMealTask == nil {
                armSecondMealTimeout(deadline: deadline)
            }
            return
        }
        guard seconds == nil, task == nil, let pending = Self.persisted else { return }
        guard store.meals.contains(where: { $0.id == pending.mealID }) else { Self.persisted = nil; return }
        // Retenu avant toute décision : la reprise automatique n'envoie pas ses glucides pendant le délai.
        EnteredMealCarbs.reserve(pending.mealID)
        switch EnteredMealPolicy.resume(mealDate: pending.mealDate, now: .now) {
        case .resume:
            guard let meal = store.meals.first(where: { $0.id == pending.mealID }) else { return }
            start(meal: meal, units: pending.units, carbs: pending.carbs, foodType: pending.foodType, bridge: bridge,
                  store: store, startedAt: pending.startedAt, unitsIndicated: pending.unitsIndicated)
        case .expired:
            Self.persisted = nil
            bridge.enteredMealCountdown(began: false)
            pendingMealID = nil
            storeRef = store
            resolveNoDose(.expired, mealID: pending.mealID, store: store)
        }
    }

    func start(meal: Meal, units: Double, carbs: Double, foodType: String, bridge: GlucoprotLoopBridge, store: Store,
               startedAt: Date = .now, unitsIndicated: Bool = false) {
        // Une seule demande en attente : l'interface bloque une nouvelle saisie pendant le délai.
        guard seconds == nil else { return }
        // Glucides retenus dès l'entrée dans le chemin différé : la reprise des repas ne les envoie ni pendant le compte
        // à rebours ni avant l'admission. Chaque issue sans dose les libère (`resolveNoDose`).
        EnteredMealCarbs.reserve(meal.id)
        self.units = units
        message = nil
        seconds = EnteredMealMessages.countdownSeconds
        pendingMealID = meal.id
        storeRef = store
        bridgeRef = bridge
        Self.persisted = Pending(mealID: meal.id, units: units, carbs: carbs, foodType: foodType, mealDate: meal.date,
                                 startedAt: startedAt, unitsIndicated: unitsIndicated)
        // Loop suspend corrections et parties automatiques pendant le délai.
        bridge.enteredMealCountdown(began: true)
        let started = startedAt
        task = Task { @MainActor in
            while !Task.isCancelled {
                let decision = EnteredMealPolicy.decide(mode: .closed, activeEpisode: false,
                    cumulativeNetUnits: units, alreadySent: 0, elapsed: Date.now.timeIntervalSince(started))
                if case .countdown(let remaining) = decision {
                    seconds = remaining
                    // Réveil au prochain changement de seconde affichée, au lieu de cinq fois par seconde.
                    let elapsed = max(0, Date.now.timeIntervalSince(started))
                    let wait = max(0.05, 1 - elapsed.truncatingRemainder(dividingBy: 1))
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    continue
                }
                guard !Task.isCancelled else { return }
                seconds = nil
                task = nil
                guard bridge.enteredMealClosedLoop else {
                    bridge.enteredMealCountdown(began: false)
                    pendingMealID = nil
                    Self.persisted = nil
                    resolveNoDose(.loopModeChanged, mealID: meal.id, store: store)
                    return
                }
                bridge.sendEnteredMeal(units: units, carbs: carbs, mealDate: meal.date, requestID: meal.id,
                                       unitsIndicated: unitsIndicated) { [self] ok, text in
                    pendingMealID = nil
                    Self.persisted = nil
                    bridge.enteredMealCountdown(began: false)
                    let wasHeld = Self.held?.mealID == meal.id
                    // Point 65 : bolus en cours, Loop met la dose en attente. Glucides envoyés tout de suite (chemin d'une
                    // admission), repas non marqué « dose annulée » ; le bandeau dit l'attente.
                    if ok, EnteredMealPolicy.isHeldWaiting(text) {
                        message = text
                        if wasHeld { return }
                        Self.held = Held(mealID: meal.id, foodType: foodType, since: .now, unitsIndicated: unitsIndicated)
                        Task { @MainActor in
                            await self.sendCarbsAfterAdmission(meal: meal, carbs: carbs, foodType: foodType, bridge: bridge, store: store)
                            guard LoopMealLog.contains(meal.id) else { return self.finishHeldNoDose(meal.id, store: store) }
                            bridge.enteredMealCarbsWritten(requestID: meal.id)
                        }
                        return
                    }
                    // Relance de l'app après une admission par Loop : la demande renvoyée est « déjà traitée ». La dose est
                    // donc partie (ou en cours) : jamais « aucune insuline envoyée », et les glucides doivent partir
                    // (revue de sécurité du 06/12/2026).
                    // (V104) Sauf pour un duo ou carré déjà lancé : la dose créditée est la sienne, le motif reste affiché.
                    let splitTaken = EnteredMealPolicy.isSplitAlreadyTaken(text)
                    let alreadyAdmitted = !ok && !splitTaken && (text == EnteredMealPolicy.alreadyHandledText
                                                                 || bridge.enteredMealDelivered(requestID: meal.id) != nil)
                    if ok || alreadyAdmitted {
                        message = ok ? text : "Dose déjà prise en charge par Loop : la notification de Loop confirme l'envoi."
                        if wasHeld { Self.held = nil; return }   // dose recalculée admise : glucides déjà dans Loop

                        // Admission par Loop : seulement maintenant les glucides partent dans Loop.
                        Task { @MainActor in await self.sendCarbsAfterAdmission(meal: meal, carbs: carbs, foodType: foodType,
                                                                                bridge: bridge, store: store) }
                        return
                    }
                    if wasHeld {
                        return finishHeldNoDose(meal.id, store: store,
                                                text: EnteredMealPolicy.noInsulinText(reason: text))
                    }
                    let asksSecond = EnteredMealPolicy.decide(mode: .closed, activeEpisode: false, cumulativeNetUnits: units,
                                                              alreadySent: 0, refusal: text) == .secondMeal
                    resolveNoDose(asksSecond ? .secondMealAsked : .refused, mealID: meal.id, store: store, reason: text)
                    // (V104) Ce que la pompe a déjà confirmé du duo ou du carré revient tout de suite sur le repas.
                    if splitTaken { store.attachEnteredMealDeliveries(bridge: bridge) }
                    if asksSecond {
                        message = text
                        secondMeal = {
                            // Les glucides n'ont jamais été envoyés : l'écran Bolus les enregistre avec la dose (Face ID),
                            // dose imposée telle quelle.
                            bridge.presentSecondMealBolus(carbs: carbs, bolus: units, date: meal.date, foodType: foodType) { dose, carbID in
                                self.secondMealScreenOpen = false
                                Self.secondMealScreen = nil
                                let recorded = EnteredMealCarbs.settleSecondMealBolus(mealID: meal.id, dose: dose, carbID: carbID,
                                                                                      meals: &store.meals)
                                if dose == nil || carbID == nil {
                                    // (V104) Duo ou carré lancé depuis cet écran, fermé sans enregistrer : c'est la dose de ce repas.
                                    if dose == nil, let covered = bridge.mealCoveredBySplitBolus(carbs: carbs, mealID: meal.id) {
                                        self.message = EnteredMealPolicy.noInsulinText(reason: covered)
                                        store.attachEnteredMealDeliveries(bridge: bridge)
                                    } else if !recorded { self.message = EnteredMealPolicy.noInsulinCarbsInLoopText }
                                    // Glucides envoyés une fois par la reprise (bolus 0), qui retrouve une entrée déjà créée.
                                    Task { @MainActor in await Glucoprot.shared?.importMealsNow() }
                                }
                            }
                        }
                        asksSecondMeal = true
                    }
                }
                return
            }
        }
    }

    /// Repas repris par un repas automatique : Loop envoie le reste. Le bandeau décompte le même délai que Loop, seconde
    /// par seconde (avant la V103, le texte restait figé). Affichage seul : rien n'est envoyé d'ici.
    /// `status` : état lu dans Loop après le délai, relu jusqu'au résultat (vraie raison de l'attente, V103).
    func showTakeover(alreadySent: Double?, remainder: Double?, admitted: Bool, surplusText: String?,
                      status: (@MainActor () -> (text: String, settled: Bool)?)? = nil) {
        let end = Date.now.addingTimeInterval(Double(EnteredMealMessages.countdownSeconds))
        func text(_ seconds: Int) -> String {
            EnteredMealMessages.takeover(alreadySent: alreadySent, remainder: remainder, admitted: admitted,
                                         surplusText: surplusText, seconds: seconds)
        }
        takeoverTask?.cancel()
        var shown = text(EnteredMealMessages.countdownSeconds)
        message = shown
        guard shown != text(0) else { return }   // aucun envoi annoncé : rien à décompter
        takeoverTask = Task { @MainActor in
            while true {
                do { try await Task.sleep(for: .seconds(max(0.05, end.timeIntervalSinceNow.truncatingRemainder(dividingBy: 1)))) }
                catch { return }
                // Bandeau fermé d'un toucher, ou remplacé par un autre message : il n'est pas réécrit.
                guard message == shown else { return }
                let left = max(0, Int(end.timeIntervalSinceNow.rounded(.up)))
                shown = text(left)
                message = shown
                if left == 0 { break }
            }
            guard let status else { return }
            // Au plus l'attente maximale de Loop (30 min), avec une marge.
            while Date.now < end.addingTimeInterval(31 * 60) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard message == shown else { return }
                guard let state = status() else {
                    // Saisie close sans envoi (repas repris ou arrêté par l'utilisateur) : le bandeau n'annonce plus rien.
                    message = nil
                    return
                }
                shown = EnteredMealMessages.takeover(alreadySent: alreadySent, status: state.text, surplusText: surplusText)
                message = shown
                if state.settled { return }
            }
        }
    }

    private func sendCarbsAfterAdmission(meal: Meal, carbs: Double, foodType: String, bridge: GlucoprotLoopBridge,
                                         store: Store) async {
        let sent = await EnteredMealCarbs.sendAfterAdmission(meal: meal, carbs: carbs, foodType: foodType, bridge: bridge)
        // Dose partie, glucides refusés : retirés du journal, la reprise automatique les renverra (jamais de dose, bolus 0).
        if !sent { message = "Dose envoyée, mais glucides non enregistrés dans Loop : ils seront renvoyés." }
    }
}

/// « Annuler tous les bolus » : arrête aussi le délai de 12 s d'un repas saisi. Même effet que « Annuler » du
/// bandeau : aucune insuline, glucides gardés. Vrai si une dose attendait.
public enum EnteredMealCountdown {
    @MainActor @discardableResult
    public static func cancelPending() -> Bool {
        guard EnteredMealDelivery.shared.seconds != nil || EnteredMealDelivery.persisted != nil else { return false }
        EnteredMealDelivery.shared.cancel()
        return true
    }
}

/// Données enregistrées avant l'indicateur : la clé manque, la dose est alors non indiquée (comportement d'avant).
extension EnteredMealDelivery.Pending {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mealID: try c.decode(UUID.self, forKey: .mealID), units: try c.decode(Double.self, forKey: .units),
                  carbs: try c.decode(Double.self, forKey: .carbs), foodType: try c.decode(String.self, forKey: .foodType),
                  mealDate: try c.decode(Date.self, forKey: .mealDate), startedAt: try c.decode(Date.self, forKey: .startedAt),
                  unitsIndicated: try c.decodeIfPresent(Bool.self, forKey: .unitsIndicated) ?? false)
    }
}

extension EnteredMealDelivery.Held {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mealID: try c.decode(UUID.self, forKey: .mealID), foodType: try c.decode(String.self, forKey: .foodType),
                  since: try c.decode(Date.self, forKey: .since),
                  unitsIndicated: try c.decodeIfPresent(Bool.self, forKey: .unitsIndicated) ?? false)
    }
}

struct EnteredMealBanner: View {
    @State private var delivery = EnteredMealDelivery.shared
    var body: some View {
        Group {
            if let seconds = delivery.seconds {
                HStack {
                    Text("\(EnteredMealPolicy.deliveryText(delivery.units, digits: 2)) envoyés dans \(seconds) s ·")
                    Button("Annuler") { delivery.cancel() }
                }
                .padding().frame(maxWidth: .infinity).background(.regularMaterial)
            } else if let message = delivery.message {
                Text(message).padding().frame(maxWidth: .infinity).background(.regularMaterial)
                    .onTapGesture { delivery.message = nil }
            }
        }
        .alert("C'est un second repas ?", isPresented: $delivery.asksSecondMeal) {
            Button("Oui") { delivery.answerSecondMeal(true) }
            Button("Non", role: .cancel) { delivery.answerSecondMeal(false) }
        } message: { Text(delivery.message ?? "") }
    }
}

extension Store {
    /// Mis à jour à chaque part confirmée. L'identité persiste même après la fin de l'épisode.
    @MainActor
    func attachAutomaticMealDelivery(episodeID: UUID, carbEntryIDs: [UUID], deliveredUnits: Double?) {
        let ids = Set(carbEntryIDs.map(\.uuidString))
        let links = LoopMealLog.links.byMeal
        var updated = meals
        for index in updated.indices {
            let meal = updated[index]
            let linked = links[meal.id].map { !ids.isDisjoint(with: $0.carbSyncIDs) } ?? false
            guard meal.automaticEpisodeID == episodeID || linked else { continue }
            updated[index].automaticEpisodeID = episodeID
            updated[index].automaticDeliveredUnits = deliveredUnits
            // Le nombre interne n'est pas présenté comme connu lorsque le compteur est absent.
            updated[index].bolus = deliveredUnits ?? 0
        }
        if meals != updated { meals = updated }
    }
}

extension Store {
    /// R10 : repas gardé dans Gluciprote, dose annulée ou refusée, glucides jamais envoyés à Loop.
    @MainActor
    /// `releaseCarbs` : vrai, le repas sort de `LoopMealLog` et la reprise envoie ses glucides à Loop avec un bolus
    /// de 0 (repas `loopDoseCancelled`) ; faux (question « second repas »), il y reste inscrit et rien ne part.
    func markLoopDoseCancelled(_ id: UUID, releaseCarbs: Bool = true) {
        guard let index = meals.firstIndex(where: { $0.id == id }) else { return }
        meals[index].loopDoseCancelled = true
        if releaseCarbs { EnteredMealCarbs.release(id) } else { EnteredMealCarbs.reserve(id) }
    }

    /// R10 : dose confirmée par la pompe pour les repas saisis récents (hors épisode).
    @MainActor
    func attachEnteredMealDeliveries(bridge: GlucoprotLoopBridge) {
        let since = Date.now.addingTimeInterval(-8 * 3600)
        var updated = meals
        for index in updated.indices where updated[index].date > since && updated[index].automaticEpisodeID == nil {
            guard let units = bridge.enteredMealDelivered(requestID: updated[index].id),
                  updated[index].enteredRequestUnits != units || updated[index].loopDoseCancelled == true else { continue }
            updated[index].enteredRequestUnits = units
            // V103 : dose refusée puis partie en deux parts. La pompe l'a confirmée, le repas n'est plus « sans dose ».
            updated[index].loopDoseCancelled = nil
        }
        if meals != updated { meals = updated }
    }
}
