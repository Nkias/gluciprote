import SwiftUI
import UserNotifications

/// Aliment en cours de saisie dans le repas.
struct DraftItem: Identifiable {
    let id = UUID()
    var food: Food
    var quantity: Double
    var mode: QuantityMode

    var item: MealItem { food.item(quantity: quantity, mode: mode) }
}

/// Identifiant de l'aliment à remplacer, pour présenter le sélecteur.
struct ReplacedDraftItem: Identifiable {
    let id: UUID
}

/// Aliment du repas dont la fiche est incohérente.
struct DoubtfulFood: Identifiable {
    let id: UUID
    let name: String
    let issue: FoodPlausibility.Issue
}

/// Photo d'assiette prise, à analyser.
struct PlatePhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct MealView: View {
    @Environment(Store.self) var store
    @Environment(LibreService.self) var libre
    @Environment(AlertMonitor.self) var monitor
    @Environment(AppNavigation.self) var navigation
    @State var items: [DraftItem] = []
    @State var glucose: Double?
    /// La glycémie vient du capteur : elle est déjà dans l'historique, on ne la ré-enregistre pas.
    @State var glucoseFromSensor = false
    /// Le dernier enregistrement ne contenait qu'une glycémie, sans aliment.
    @State var savedGlucoseOnly = false
    /// Carte Glycémie à l'écran ; sortie par le défilement, la glycémie du capteur reste affichée en haut.
    @State var glucoseCardVisible = true
    /// Nombre de messages d'alerte non lus, montré par « Alerte à vérifier » (V106).
    @State var inboxUnread = 0
    @State var showingPicker = false
    @State var pendingReviews = 0
    /// Photo de l'assiette : appareil photo, puis analyse par l'IA.
    @State var takingPlatePhoto = false
    @State var platePhoto: PlatePhoto?
    /// « Capteur défaillant » : confirmation, et fin de la déclaration en cours (relue de Loop).
    @State var confirmingSensorFault = false
    @State var sensorFaultySince: Date?
    /// Heure de la dernière glycémie tapée à la main (capteur déclaré défaillant : elle vaut 15 min pour une dose).
    @State var manualGlucoseAt: Date?
    /// Heure d'une mesure manuelle effacée parce qu'elle avait plus de 15 min, pour le dire.
    @State var expiredManualGlucoseAt: Date?
    @State var cuttingBasal = false
    /// La glycémie tapée est déjà dans l'historique (bouton « Enregistrer cette mesure ») : pas de doublon au repas.
    @State var manualGlucoseLogged = false
    @State var basalCutMessage: String?
    /// Repas plus petit que ce que Loop a envoyé (04/12/2026) : choix fait (« Couper la basale » ou « Ne rien
    /// couper »), et message.
    @State var excessMessage: String?
    @State var handlingExcess = false
    /// Rappel du repère de taille, avant d'ouvrir l'appareil photo.
    @State var remindingPhotoReference = false
    @State var showingSaved = false
    @State var moment = MealMoment.suggested(for: .now)
    /// Vrai quand le moment a été choisi à la main : il ne suit plus l'heure jusqu'au prochain repas.
    @State var momentIsManual = false
    /// Les glucides servent à se resucrer : aucun bolus n'est proposé.
    @State var resugar = false
    @Environment(\.loopBridge) var loop
    /// Insuline encore active (selon Loop, ou estimée d'après les repas), retirée du bolus calculé.
    @State var activeReading: ActiveInsulinReading?
    var insulinOnBoard: Double? { activeReading?.forDose(usesPump: usesPump) }
    /// Bolus réellement fait sur la pompe (sans pompe connectée). Vide : le bolus proposé.
    @State var doneBolus: Double?
    /// Avec une pompe configurée : bolus envoyé par Loop, ou injecté au stylo (pompe en panne).
    @State var platePhotos: [Data] = []
    @State var plateEstimate: PlateEstimate?
    /// Photos déjà entrées dans le repas, plat par plat (une autre vue du même plat remplace, jamais d'addition en double).
    @State var plateBuffer = PlateMealBuffer()
    /// Aliment du repas à remplacer par un autre (aliment reconnu à tort sur une photo).
    @State var replacingItem: UUID?
    @State var choosingPlateSource = false
    /// Brouillon sur disque : écrit seulement après la reprise éventuelle de celui d'avant (sinon il serait écrasé).
    @State var draftReady = false
    @State var draftReminder: String?
    @State var saveExitMessage: String?
    @State var plateNeedsAI = false
    @State var enteredDelivery = EnteredMealDelivery.shared
    @State var bolusRoute = BolusRoute.pump
    /// V104 : Normal, Duo ou Carré, et durée du carré (la dernière utilisée).
    @State var mealSplit = MealSplitChoice.initial
    @State var squareMinutes = MealSplitChoice.squareMinutes(
        stored: UserDefaults.standard.object(forKey: MealSplitChoice.squareMinutesKey) as? Int)
    @State var loopError = false
    /// Envoi à Loop en cours : le bouton est désactivé, pour ne rien noter deux fois.
    @State var sending = false
    @State var showingHypoAlert = false
    /// Dernier repas enregistré, pour pouvoir le corriger tout de suite.
    @State var savedMeal: Meal?
    @State var editingMeal: Meal?
    /// La glycémie a été tapée à la main : le capteur ne la remplace plus jusqu'au prochain repas.
    @State var glucoseIsManual = false
    /// Glycémie en cours de frappe : rien n'en tient compte (alerte, statut, dose) avant « Valider » (V102, 5.1).
    @State var glucoseEntry = GlucoseEntryDraft()
    @Environment(\.scenePhase) var scenePhase
    @State var savedMoment = MealMoment.breakfast
    @State var namingTemplate = false
    /// Brouillon de l'onglet Préparer repris ici : effacé quand le repas est enregistré.
    @State var pendingDraftID: UUID?
    /// Le repas préparé chargé ici a été enregistré ailleurs (bouton « J'ai injecté » de l'alerte).
    @State var preparedAlreadyRecorded = false
    /// Repas préparé arrivé alors qu'un repas est déjà en cours de saisie : remplacer ou non.
    @State var replacingWith: PendingMeal?
    @State var templateName = ""
    @State var templateSaved = false
    @FocusState var keyboardFocused: Bool

    var mealItems: [MealItem] { items.map(\.item) }
    var totalCarbs: Double { mealItems.reduce(0) { $0 + $1.carbs } }
    var totalProtein: Double { mealItems.reduce(0) { $0 + $1.protein } }
    var totalFat: Double { mealItems.reduce(0) { $0 + ($1.fat ?? 0) } }
    var totalSalt: Double { mealItems.reduce(0) { $0 + $1.salt } }
    var totalKcal: Double { mealItems.reduce(0) { $0 + ($1.kcal ?? 0) } }
    var kcalText: String {
        "\(mealItems.contains { $0.kcal == nil } ? "au moins " : "")\(totalKcal.fr(0)) kcal"
    }

    /// Hypo vue par le capteur (Loop ou LibreLinkUp) il y a moins de 15 min, même si le champ Glycémie est vide.
    var sensorShowsLow: Bool {
        guard sensorFaultySince == nil, let reading = store.glucoseReadings.last(where: { $0.source.isSensor }) ?? libre.current?.reading,
              Date.now.timeIntervalSince(reading.date) < 15 * 60 else { return false }
        return reading.value(in: store.settings.glucoseUnit) < store.settings.glucoseUnit.hypoThreshold
    }

    var result: BolusResult {
        BolusCalculator.compute(
            carbs: totalCarbs,
            glucose: glucose,
            settings: store.settings,
            at: .now,
            resugar: resugar || (glucose == nil && sensorShowsLow),
            insulinOnBoard: insulinOnBoard ?? 0,
            carbsOnBoard: GlucoseModel.carbsOnBoard(meals: store.insulinMeals, at: .now),
            carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: store.insulinMeals, at: .now, settings: store.settings),
            insulinUnknown: insulinUnknown
        )
    }

    /// Début de l'absence d'insuline active, et attente avant de demander une glycémie au doigt.
    @State var insulinUnknownSince: Date?
    static let insulinUnknownPrompt: TimeInterval = 5 * 60
    var asksFingerGlucose: Bool {
        insulinUnknown && insulinUnknownSince.map { Date.now.timeIntervalSince($0) >= Self.insulinUnknownPrompt } == true
    }

    /// Avec une pompe, une insuline active inconnue n'est jamais comptée 0 (V103, D4).
    var insulinUnknown: Bool { usesPump && insulinOnBoard == nil }

    /// Délai idéal avant de manger et effet attendu du bolus, si un bolus est prévu.
    var bolusTiming: BolusTiming? {
        guard store.settings.tracksGlucose, let glucose, !result.isWithheld, !items.isEmpty else { return nil }
        let forecast = GlucoseForecast.make(readings: store.glucoseReadings, meals: store.insulinMeals, settings: store.settings)
        return BolusTiming.make(
            glucose: glucose, trend: forecast?.trend, unexplained: forecast?.unexplainedTrend ?? 0,
            meals: store.insulinMeals, carbs: totalCarbs, bolus: usesPump ? result.total : injectedBolus,
            settings: store.settings
        )
    }

    /// Carte « dose de l'heure du repas », relue à chaque changement (hors de la liste : une ligne vide sinon).
    @State var habitualCard: HabitualMealCardInfo?

    var body: some View {
        NavigationStack {
            AnyView(mealFormWithSheets)
            .alert("Repas déjà enregistré", isPresented: $preparedAlreadyRecorded) {
                Button("OK") {}
            } message: {
                Text("Ce repas préparé a été enregistré depuis la notification « J'ai injecté ». Rien n'a été ajouté une deuxième fois : retrouve-le dans Journée.")
            }
            // Le moment suit l'heure : au retour dans l'app et chaque minute.
            .onAppear {
                refreshMoment()
                refreshInsulinOnBoard()
                fillGlucoseFromSensor()
            }
            .onChange(of: freshSensorReading?.date) {
                fillGlucoseFromSensor()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshMoment()
                    refreshInsulinOnBoard()
                    sensorFaultySince = loop?.sensorFaultySince
                    fillGlucoseFromSensor()
                }
            }
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
                refreshMoment()
                refreshInsulinOnBoard()
                pendingReviews = loop?.pendingPumpReviews ?? 0
                // Une mesure du capteur trop ancienne n'est plus proposée.
                if glucoseFromSensor && freshSensorReading == nil {
                    glucose = nil
                    glucoseFromSensor = false
                }
                // Mesure du capteur affichée en haut et champ vide : elle est reprise (sauf pendant la frappe).
                if glucose == nil, !keyboardFocused { fillGlucoseFromSensor() }
            }
            // Champ vidé puis clavier fermé : la mesure du capteur revient, le bolus ne reste jamais sans glycémie
            // alors que le capteur en affiche une.
            .onChange(of: keyboardFocused) { _, focused in
                // Champ vidé, clavier fermé : la valeur précédente est retirée, le capteur reprend.
                if !focused, glucoseEntry.isCleared { commitGlucoseEntry() }
                if !focused, glucose == nil { fillGlucoseFromSensor() }
            }
            .onChange(of: result.isLowGlucose) { _, isLow in
                if isLow { showingHypoAlert = true }
            }
            .alert("Hypoglycémie", isPresented: $showingHypoAlert) {
                Button("J'ai compris") {}
            } message: {
                Text("Ta glycémie est sous \(store.settings.formatGlucose(store.settings.glucoseUnit.hypoThreshold)). Resucre-toi tout de suite avec 15 g de sucre rapide, par exemple \(QuickSugar.examples(15)). Pas de bolus. La démarche complète est affichée dans la section Bolus.")
            }
            .alert("Loop n'a pas enregistré le repas", isPresented: $loopError) {
                Button("OK") {}
            } message: {
                Text("Les glucides n'ont pas pu être envoyés à Loop. Le repas n'est pas enregistré : réessaie.")
            }
            .alert("Repas enregistré", isPresented: $showingSaved) {
                if let savedMeal {
                    Button("Modifier") { editingMeal = savedMeal }
                }
                Button("OK") {}
            } message: {
                Text(savedGlucoseOnly
                     ? "Glycémie ajoutée au graphique de l'onglet Suivi."
                     : "Ajouté à « \(savedMoment.label) » dans l'onglet Journée. Tu pourras le modifier plus tard en le touchant dans cet onglet.")
            }
        }
        .task {
            // Dose de l'heure du repas : relue à chaque changement signalé par Loop, et chaque minute en secours.
            while !Task.isCancelled {
                habitualCard = loop?.habitualMealCard()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: loop?.automaticMealDeliveryDidChange ?? Notification.Name("glucoprot.none"))) { _ in
            habitualCard = loop?.habitualMealCard()
        }
    }

    // Corps découpé en trois propriétés : en un seul bloc, Xcode 26.6 dépasse son délai d'analyse.
    // Grosses sections en `AnyView` : sinon leur taille s'ajoute à chaque niveau et la pile de 1 Mo déborde au lancement
    // sur iPhone (plantage).
    var mealFormBase: some View {
            Form {
                // Carte de l'heure du repas : seulement quand une dose est proposée (sinon aucune ligne, pas même vide).
                if store.settings.tracksGlucose, loop != nil, let habitualCard {
                    HabitualMealCardSection(card: habitualCard)
                }
                // « Je mange » : gros bouton toujours présent en haut de l'écran principal, ouvre l'écran de Loop.
                if store.settings.tracksGlucose, let loop {
                    Section {
                        Button {
                            loop.presentAnnouncedMeal()
                        } label: {
                            // Assiette et couverts à droite du texte (demande de conception).
                            HStack(spacing: 12) {
                                Text("Je mange")
                                Text("🍽️").font(.system(size: 30)).accessibilityHidden(true)
                            }
                            .font(.title3.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    }
                }
                AlertReviewLink(unread: inboxUnread, loop: loop, pending: pendingReviews)
                // V106 : les autres bandeaux (insuline sans repas, alcool, basale au stylo) sont dans « Messages d'alerte ».
                SaveErrorBanner()
                if store.settings.tracksGlucose && !store.settings.isConfigured {
                    Section {
                        Label(
                            "Renseigne d'abord ton ratio, ta cible et ta sensibilité dans la Configuration.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.orange)
                    }
                }

                // Onglet Principal (15/11/2026), de haut en bas : glycémie épinglée (bandeau du haut), bolus et
                // suspension renvoyés vers Loop, insuline active, prévision sur 6 h de l'algorithme qui pilote, repas.
                if store.settings.tracksGlucose {
                    AnyView(loopActionsSection)
                    PilotForecastSection()
                    Section {
                        NavigationLink {
                            ForecastAIView()
                        } label: {
                            Label("Prévision IA à 6 h : exporter, demander à une IA, importer la réponse", systemImage: "sparkles")
                        }
                    }
                    AnyView(glucoseSection)
                }

                Section {
                    // Pastilles des moments : celle du moment choisi reste visible.
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(MealMoment.allCases) { choice in
                                    Button(choice.label) {
                                        moment = choice
                                        momentIsManual = true
                                    }
                                    .buttonStyle(ChipButtonStyle(selected: choice == moment))
                                    .id(choice)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .onAppear { proxy.scrollTo(moment, anchor: .center) }
                        .onChange(of: moment) { withAnimation { proxy.scrollTo(moment, anchor: .center) } }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                } header: {
                    Text("Constitution du repas")
                } footer: {
                    if momentIsManual {
                        Button("Revenir au moment selon l'heure") {
                            momentIsManual = false
                            moment = .suggested(for: .now)
                        }
                        .font(.footnote)
                    } else {
                        Text("Choisi automatiquement selon l'heure.")
                    }
                }

                // Repas déjà préparés : regroupés ici, dans la partie Repas (plus tout en haut de l'écran).
                if pendingDraftID == nil {
                    PreparedMealBanner(moment: moment, insulinOnBoard: insulinOnBoard)
                }
                if !store.favorites.isEmpty {
                    AnyView(favoritesSection)
                }
                if let draftReminder {
                    MealDraftReminder(text: draftReminder) { self.draftReminder = nil }
                }
                AnyView(itemsSection)
                if !items.isEmpty {
                    AnyView(nutrientsSection)
                }
                // Fiche aliment incohérente : alerte rouge avant le calcul du bolus.
                if !doubtfulItems.isEmpty {
                    AnyView(doubtfulSection)
                }
                // Dès qu'une glycémie est connue : bolus repas, correction seule ou démarche d'hypo.
                if store.settings.tracksGlucose && (!items.isEmpty || glucose != nil) {
                    #if targetEnvironment(simulator)
                    if usesPump && !items.isEmpty {
                        Section {
                            MealHistoryContext(meals: store.meals, reference: .now, draftGrams: totalCarbs)
                        }
                    }
                    #endif
                    AnyView(bolusSection)
                }
                if store.settings.tracksGlucose { AnyView(SimulateMealSection(carbs: totalCarbs, resugar: resugar)) }
                // Toujours visible, même vide, pour qu'on sache où enregistrer.
                AnyView(saveSection)

                TodaySummary(currentCarbs: totalCarbs, currentProtein: totalProtein, currentKcal: totalKcal, currentMoment: moment)
            }
            .themedList()
            .alertInboxUpdates($inboxUnread, loop: loop)
            .onAppear { pendingReviews = loop?.pendingPumpReviews ?? 0 }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { pendingReviews = loop?.pendingPumpReviews ?? 0 }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // Glycémie épinglée : toujours visible, même en faisant défiler la page.
                if store.settings.tracksGlucose {
                    StickyGlucoseBar(sensorFaulty: sensorFaultySince != nil, manualGlucose: glucoseFromSensor ? nil : glucose,
                                     manualAt: manualGlucoseAt)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: glucoseCardVisible)
            .navigationTitle("Principal")
            // Titre toujours dans la barre : le grand titre laissait une bande vide au-dessus de la glycémie.
            .navigationBarTitleDisplayMode(.inline)
            .menuButton()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !items.isEmpty || hasManualGlucose {
                        Button("Effacer", role: .destructive, action: reset)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { keyboardFocused = false }
                }
            }
            .sheet(item: $editingMeal) { meal in
                MealEditor(meal: meal)
            }
            .alert("Repas favori", isPresented: $namingTemplate) {
                TextField("Nom", text: $templateName)
                Button("Annuler", role: .cancel) {}
                Button("Enregistrer", action: saveTemplate)
            } message: {
                Text("Donne un nom à ce repas pour le retrouver d'une touche.")
            }
            .alert("Repas favori enregistré", isPresented: $templateSaved) {
                Button("OK") {}
            } message: {
                Text("Il apparaît dans l'onglet Préparer.")
            }
            .alert("Remplacer le repas en cours ?", isPresented: Binding(get: { replacingWith != nil }, set: { if !$0 { replacingWith = nil } })) {
                Button("Remplacer") {
                    if let pending = replacingWith {
                        items = []
                        // La dose tapée et le resucrage du repas remplacé ne valent pas pour celui-ci.
                        doneBolus = nil
                        resugar = false
                        mealSplit = .normal
                        load(pending)
                    }
                    replacingWith = nil
                }
                Button("Annuler", role: .cancel) { replacingWith = nil }
            } message: {
                Text("Les aliments déjà saisis sont remplacés par ceux du repas préparé.")
            }
            .sheet(isPresented: $showingPicker) {
                FoodPicker { food, quantity, mode in
                    items.append(DraftItem(food: food, quantity: quantity, mode: mode))
                }
            }
            .sheet(item: Binding(get: { replacingItem.map { ReplacedDraftItem(id: $0) } }, set: { replacingItem = $0?.id })) { target in
                FoodPicker { food, quantity, mode in
                    guard let index = items.firstIndex(where: { $0.id == target.id }) else { return }
                    items[index].food = food
                    items[index].quantity = quantity
                    items[index].mode = mode
                }
            }
            .fullScreenCover(isPresented: $takingPlatePhoto) {
                CameraPicker { image in
                    takingPlatePhoto = false
                    guard let image else { return }
                    // Laisse l'appareil photo se refermer avant d'ouvrir l'analyse.
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        platePhoto = PlatePhoto(image: image)
                    }
                }
                .ignoresSafeArea()
            }
    }

    var mealFormWithSheets: some View {
            AnyView(mealFormBase)
            .alert("Capteur défaillant ?", isPresented: $confirmingSensorFault) {
                Button("Passer en boucle ouverte", role: .destructive) {
                    loop?.setSensorFaulty(true)
                    sensorFaultySince = loop?.sensorFaultySince
                    // Une valeur reprise du capteur ne sert plus : la glycémie se saisit au doigt.
                    if glucoseFromSensor {
                        glucose = nil
                        glucoseFromSensor = false
                    }
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Loop passe en boucle ouverte : plus aucun bolus ni basale automatique, et les valeurs du capteur ne servent plus (ni alarme d'hypo, ni calcul). Tu saisis ta glycémie au doigt ; elle sert 15 min pour calculer une dose. Rien ne revient tout seul : touche « Le capteur remarche » quand c'est réglé, et la boucle d'avant reprend.")
            }
            .task {
                sensorFaultySince = loop?.sensorFaultySince
                // Capteur déclaré défaillant : une mesure manuelle de plus de 15 min est effacée, pour qu'aucune dose
                // ne soit calculée dessus.
                while !Task.isCancelled {
                    expireManualGlucoseIfNeeded()
                    try? await Task.sleep(for: .seconds(20))
                }
            }
            .alert("Basale", isPresented: Binding(get: { basalCutMessage != nil }, set: { if !$0 { basalCutMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(basalCutMessage ?? "")
            }
            .task { restoreDraft() }
            .onChange(of: draftToken) { writeDraft() }
            .alert("Repas non enregistré", isPresented: Binding(get: { saveExitMessage != nil }, set: { if !$0 { saveExitMessage = nil } })) {
                Button("OK") {}
            } message: {
                Text(saveExitMessage ?? "")
            }
            .alert("Repère de taille", isPresented: $remindingPhotoReference) {
                Button("Prendre la photo") { takingPlatePhoto = true }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("À la maison : ta vaisselle enregistrée suffit. Au restaurant : pose une carte bancaire à côté du plat. Prends la photo du dessus ; tu pourras ajouter une vue de côté et les autres plats ensuite.")
            }
            // Les trois sources d'une photo d'assiette ; le repère de taille est rappelé avant la prise de vue.
            .platePhotoSources(isPresented: $choosingPlateSource, onCamera: { remindingPhotoReference = true },
                               onImage: { image in platePhoto = PlatePhoto(image: image) })
            .alert("Analyse par l'IA", isPresented: $plateNeedsAI) {
                Button("Ouvrir la configuration") { navigation.tab = .settings }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("L'analyse d'une photo d'assiette demande une IA (Claude ou OpenAI). Branche-la dans Configuration › Intelligence artificielle.")
            }
            .sheet(item: $platePhoto) { photo in
                PlateAnalysisView(image: photo.image, model: store.settings.plateModel, lastDish: plateBuffer.dishes.last, onApply: applyPlate)
            }
            // Plat validé dans l'onglet Conseils : ajouté au repas en cours, avec son moment.
            .onChange(of: navigation.pendingMeal, initial: true, takePendingMeal)
            // Tous les aliments du repas préparé retirés à la main : ce n'est plus lui, son brouillon reste.
            .onChange(of: items.isEmpty) { _, empty in if empty { pendingDraftID = nil; mealSplit = .normal } }
            // Repas préparé enregistré depuis la notification pendant qu'il était chargé ici : l'écran se vide.
            .onChange(of: store.drafts) {
                if let pendingDraftID, !sending, !store.isLiveDraft(pendingDraftID) {
                    reset()
                    preparedAlreadyRecorded = true
                }
            }
    }
}
