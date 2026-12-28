import SwiftUI
import ActivityKit

struct SettingsView: View {
    /// Version installée, ex. « 3.14.9 (82) » : version, puis numéro de compilation (celui de Loop dans Loop).
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Vrai quand les réglages sont ouverts en feuille (v2) plutôt qu'en onglet (v1).
    @Environment(\.isPresented) private var isPresented
    /// Ouvert depuis le menu ☰ : la flèche de retour suffit, pas de « Fermer » en plus.
    @Environment(\.menuAction) private var menuAction
    @Environment(LibreService.self) private var libre
    @Environment(\.loopBridge) private var loop
    @Environment(HealthSync.self) private var health: HealthSync?

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $store.settings.tracksGlucose) {
                        Label("Suivi du diabète", systemImage: "drop.fill")
                    }
                    // Loop pilote une vraie pompe : son écran ne doit jamais disparaître.
                    .disabled(store.settings.tracksGlucose && loop?.pilotsRealPump == true)
                    if store.settings.tracksGlucose {
                        Picker("Type de diabète", selection: $store.settings.diabetesType) {
                            ForEach(DiabetesType.allCases) { Text($0.label).tag($0) }
                        }
                        // Loop pilote la pompe lui-même : rien à préciser.
                        if loop?.pilotsRealPump != true {
                            Picker("Pompe gérée par", selection: $store.settings.pumpManagedBy) {
                                ForEach(PumpManagement.allCases) { Text($0.label).tag($0) }
                            }
                        }
                        // Date de bascule vers Gluciprote : notée seule, corrigeable (rapport avant / après).
                        if let since = store.settings.gluciprotePumpSince {
                            DatePicker("Pompe pilotée par Gluciprote depuis",
                                       selection: Binding(get: { since }, set: { store.settings.gluciprotePumpSince = $0 }),
                                       in: ...Date.now, displayedComponents: .date)
                        }
                    }
                } footer: {
                    Text(store.settings.tracksGlucose
                         ? (loop?.pilotsRealPump == true
                            ? "Glycémie, bolus, basale et insuline sont suivis. Loop pilote la pompe : le suivi ne peut pas être coupé tant qu'elle est reliée."
                            : "Glycémie, bolus, basale et insuline sont suivis.")
                         : loop == nil
                            ? "Profil sans diabète : seuls les glucides, protéines et calories des repas sont suivis. Glycémie, bolus et insuline sont masqués ; tes données restent enregistrées."
                            : "Profil sans diabète : seuls les glucides, protéines et calories des repas sont suivis. Loop, la pompe, glycémie, bolus et insuline sont masqués ; tes données restent enregistrées.")
                }

                // Sans suivi du diabète, l'îlot affiche les briques sans glycémie (calories, protéines, pouls) : celui
                // de l'app seule, ou dans Loop son activité en direct ; la montre ancienne aussi, dans les deux apps.
                if !store.settings.tracksGlucose {
                    Section {
                        SettingsLink(title: "Dynamic Island", symbol: "capsule.portrait", color: Theme.protein, soft: Theme.proteinSoft,
                                     value: islandValue) {
                            SettingsPage(title: "Dynamic Island") { IslandSection() }
                        }
                        watchLink
                    }
                }

                // Groupe « Alertes » (mode, coupure) : AlertsSettingsGroup.swift.
                Section {
                    AlertsSettingsLink(loop: loop)
                    // V106 lotE
                    AlertMessagesSettingsLink(loop: loop)
                }

                Section("Mon profil") {
                    SettingsLink(title: "Taille, poids et calories", symbol: "figure", color: Theme.kcal, soft: Theme.kcalSoft,
                                 value: profileValue) {
                        WeightSettingsPage()
                    }
                }

                if store.settings.tracksGlucose {
                summarySection

                // V106 lotQ
                if let loop { FrozenSettingsLink(loop: loop) }

                Section("Insuline") {
                    if let loop {
                        SettingsLink(title: "Loop", symbol: "circle.circle", color: Theme.accent, soft: Theme.accentSoft,
                                     value: loop.isPumpConfigured ? "Pompe connectée" : (loop.predictionWithoutPump ? "Sans pompe, sécurité levée" : "Sans pompe")) {
                            SettingsPage(title: "Loop") { LoopSection() }
                        }
                    } else {
                        // Mêmes réglages et mêmes sécurités que dans Loop, pour le calcul du bolus.
                        SettingsLink(title: "Sécurités", symbol: "shield.lefthalf.filled", color: Theme.danger, soft: Theme.dangerSoft,
                                     value: store.settings.maxBolus.map { "max \($0.fr(2)) U" } ?? "à régler") {
                            SettingsPage(title: "Réglages et sécurités") { LoopTherapySection() }
                        }
                    }
                    SettingsLink(title: "Basale", symbol: "chart.bar.xaxis", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: store.settings.basalProfile.isEmpty
                                    ? "Non saisie"
                                    : "\(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(1)) U / 24 h") {
                        BasalSettingsPage()
                    }
                    SettingsLink(title: "Ratio insuline / glucides", symbol: "divide", color: Theme.carbs, soft: Theme.carbsSoft,
                                 value: store.settings.hasCarbRatioPlages ? "\(store.settings.carbRatioSchedule.count) plages" : "\(store.settings.carbRatio.fr()) g") {
                        SettingsPage(title: "Ratio insuline / glucides") { RatioSection() }
                    }
                    SettingsLink(title: "Correction", symbol: "scope", color: Theme.accent, soft: Theme.accentSoft,
                                 value: "\(store.settings.targetGlucose.fr(store.settings.glucoseUnit.fractionDigits)) · \(store.settings.sensitivity.fr(store.settings.glucoseUnit.fractionDigits))") {
                        SettingsPage(title: "Correction") { CorrectionSection() }
                    }
                    SettingsLink(title: "Pompe", symbol: "cross.vial", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: "pas de \(store.settings.bolusStep.fr(3)) U") {
                        SettingsPage(title: "Pompe") { PumpSection() }
                    }
                }

                Section("Glycémie") {
                    SettingsLink(title: "Capteur FreeStyle Libre", symbol: "sensor.tag.radiowaves.forward", color: Theme.accent, soft: Theme.accentSoft,
                                 value: libreStatus) {
                        SettingsPage(title: "Capteur FreeStyle Libre") { LibreSection() }
                    }
                    SettingsLink(title: "Prévisions et alertes", symbol: "bell.badge", color: Theme.danger, soft: Theme.dangerSoft,
                                 value: store.settings.forecastAlerts ? "Activées" : "Coupées") {
                        SettingsPage(title: "Prévisions et alertes") { AlertsSection() }
                    }
                    // Dans Loop, l'îlot est celui de Loop : la page y règle « Mes îlots » et l'activité en direct de Loop.
                    SettingsLink(title: "Dynamic Island", symbol: "capsule.portrait", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: islandValue) {
                        SettingsPage(title: "Dynamic Island") { IslandSection() }
                    }
                    watchLink
                    SettingsLink(title: "Plage cible des graphiques", symbol: "arrow.up.and.down", color: Theme.good, soft: Theme.goodSoft,
                                 value: "\(store.settings.rangeLow.fr(store.settings.glucoseUnit.fractionDigits)) – \(store.settings.rangeHigh.fr(store.settings.glucoseUnit.fractionDigits))") {
                        SettingsPage(title: "Plage cible") { RangeSection() }
                    }
                }
                }

                // V106 lotHI
                LotHISettingsSection()
                // fin V106 lotHI

                Section("Alimentation") {
                    // Heures des repas : alerte du bolus (Loop) et « Prochain repas » de l'îlot.
                    SettingsLink(title: "Heures des repas", symbol: "clock", color: Theme.carbs, soft: Theme.carbsSoft,
                                 value: store.settings.mealTimes.isEmpty && store.settings.mealTimeRules.isEmpty ? "Auto" : "Réglées") {
                        SettingsPage(title: "Heures des repas") {
                            MealHoursSection(footer: loop != nil
                                             ? "L'alerte du bolus vise ces heures, et l'îlot annonce le prochain repas."
                                             : "Elles annoncent le prochain repas dans l'îlot.")
                        }
                    }
                    SettingsLink(title: "Protéines", symbol: "fork.knife", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: "\(store.settings.proteinGoal.fr(0)) g / jour") {
                        SettingsPage(title: "Protéines") { ProteinSection() }
                    }
                    SettingsLink(title: "Objectifs", symbol: "target", color: Theme.accent, soft: Theme.accentSoft,
                                 value: GoalSettingsView.summary(store.settings)) {
                        GoalSettingsView()
                    }
                    SettingsLink(title: "Repères par jour", symbol: "checklist", color: Theme.good, soft: Theme.goodSoft,
                                 value: "7 repères") {
                        SettingsPage(title: "Repères par jour") { GuidesSection() }
                    }
                    SettingsLink(title: "Cholestérol", symbol: "heart.text.square", color: Theme.danger, soft: Theme.dangerSoft,
                                 value: store.settings.tracksCholesterol
                                    ? store.lipidResults.max(by: { $0.date < $1.date })?.resolvedLDL.map { "LDL \($0.fr(2)) g/L" } ?? "Suivi actif"
                                    : "Désactivé") {
                        SettingsPage(title: "Cholestérol") { CholesterolPage() }
                    }
                }

                Section {
                    SettingsLink(title: "Intelligence artificielle", symbol: "sparkles", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: "\(store.settings.aiProvider.shortName) · \(store.settings.plateModel.name(for: store.settings.aiProvider))") {
                        SettingsPage(title: "Intelligence artificielle") { AISection() }
                    }
                    // Module « Vaisselle de la maison » : son point de branchement dans la Configuration.
                    if AppModule.tableware.isConnected {
                        SettingsLink(title: "Vaisselle de la maison", symbol: "circle.circle", color: Theme.protein, soft: Theme.proteinSoft,
                                     value: { let n = TablewareStore.load().count; return n == 0 ? "Repère pour les photos" : "\(n) pièce\(n > 1 ? "s" : "")" }()) {
                            TablewareSettingsView()
                        }
                    }
                    SettingsLink(title: "Modules", symbol: "puzzlepiece.extension", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: "\(AppModule.allCases.filter(\.isConnected).count) sur \(AppModule.allCases.count) connectés") {
                        ModulesSettingsView()
                    }
                    SettingsLink(title: "Historique des réponses de l'IA", symbol: "clock.arrow.circlepath", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: "\(ClaudeHistory.shared.entries.count) réponse\(ClaudeHistory.shared.entries.count > 1 ? "s" : "")") {
                        ClaudeHistoryView()
                    }
                    // V106 lotG
                    ArchiveSettingsLink()
                    SettingsLink(title: "Sauvegarde", symbol: "square.and.arrow.down", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: loop?.fullBackup != nil && ExportReminder.isLate(reference: ExportReminder.reference(), now: .now)
                                     ? "Export en retard" : "Exporter, importer") {
                        BackupPage()
                    }
                    // V106 lot J : rapports de recherche calculés sur le Mac, en lecture seule.
                    SettingsLink(title: "Recherche", symbol: "doc.text.magnifyingglass", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: { let n = ResearchReportStore.standard.count; return n == 0 ? "Rapports du Mac" : "\(n) rapport\(n > 1 ? "s" : "")" }()) {
                        ResearchReportsView()
                    }
                    if let health {
                        SettingsLink(title: "Santé", symbol: "heart.fill", color: Theme.danger, soft: Theme.dangerSoft,
                                     value: healthStatus(health)) {
                            SettingsPage(title: "Santé") { HealthSection(health: health) }
                        }
                    }
                    SettingsLink(title: "Apnée du sommeil (myAir)", symbol: "bed.double.fill", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: myAirStatus) {
                        SettingsPage(title: "Apnée du sommeil") { MyAirSection() }
                    }
                } header: {
                    Text("Connexions et données")
                } footer: {
                    Text("Gluciprote est une aide au calcul et ne remplace pas un avis médical.")
                }

                Section {
                    LabeledContent("Version", value: Self.appVersion)
                }
            }
            .themedList()
            .navigationTitle("Configuration")
            .menuButton()
            .toolbar {
                if isPresented && menuAction == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Fermer") { dismiss() }
                    }
                }
            }
        }
    }

    /// Résumé des réglages du bolus, ou invitation à les valider.
    @ViewBuilder
    private var summarySection: some View {
        let settings = store.settings
        let digits = settings.glucoseUnit.fractionDigits
        Section {
            VStack(alignment: .leading, spacing: 12) {
                if settings.isConfigured {
                    Label("Réglages validés", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.heroAccent)
                } else {
                    Label("Réglages à vérifier", systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.warning)
                }
                HStack(alignment: .top) {
                    summaryValue("Ratio", settings.hasCarbRatioPlages ? "\(settings.carbRatioSchedule.count) plages" : "1 U / \(settings.carbRatio.fr()) g")
                    summaryValue("Cible", settings.targetGlucose.fr(digits))
                    summaryValue("Sensibilité", settings.sensitivity.fr(digits))
                }
                if !settings.isConfigured {
                    Button("Valider mes réglages") {
                        store.settings.isConfigured = true
                    }
                    .buttonStyle(SoftButtonStyle(filled: true))
                    // Accent foncé du mode clair : le texte blanc reste lisible sur la carte sombre.
                    .environment(\.colorScheme, .light)
                }
            }
            .padding(.vertical, 6)
            .heroRows()
        } footer: {
            if !settings.isConfigured {
                Text("Utilise les valeurs définies avec ton diabétologue, identiques à celles de ta pompe.")
            }
        }
    }

    private func summaryValue(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.heroMuted)
            Text(value)
                .font(.title3.bold())
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// « 75 kg · 1630 kcal », ou « À renseigner » sans taille ni poids.
    private var profileValue: String {
        guard let needs = store.settings.energyNeeds else { return "À renseigner" }
        return "\(store.settings.weightKg.fr(0)) kg · \(needs.goal.fr(0)) kcal"
    }

    private func healthStatus(_ health: HealthSync) -> String {
        guard store.settings.writeEnabled else { return store.settings.readEnabled ? "Lecture" : "Désactivé" }
        if case .readOnly = health.role { return "Lecture seule" }
        return health.access == .denied ? "Accès refusé" : "Écriture"
    }

    private var myAirStatus: String {
        let myAir = MyAirService.shared
        guard myAir.isEnabled else { return "Désactivé" }
        switch myAir.status {
        case .notConnected: return "Non connecté"
        case .working: return "Connexion…"
        case .needsCode: return "Code à saisir"
        case .connected: return "Connecté"
        case .failed: return "Erreur"
        }
    }

    /// Configuration › Apple Watch (ancienne) : l'événement du calendrier « Gluciprote montre ».
    private var watchLink: some View {
        SettingsLink(title: "Apple Watch (ancienne)", symbol: "applewatch", color: Theme.danger, soft: Theme.dangerSoft,
                     value: store.settings.watchCalendarEnabled ? "Activée" : "Coupée") {
            SettingsPage(title: "Apple Watch (ancienne)") { WatchCalendarSection() }
        }
    }

    /// Valeur de la ligne « Dynamic Island » : dans Loop, le réglage de l'activité en direct de Loop.
    private var islandValue: String {
        if let loop { return loop.liveActivityEnabled ? (store.settings.tracksGlucose ? "Par Loop" : "Activé") : "Coupé" }
        return store.settings.islandEnabled ? "Activé" : "Coupé"
    }

    private var libreStatus: String {
        switch libre.status {
        case .notConfigured: "Non connecté"
        case .idle: "En attente"
        case .syncing: "Connexion…"
        case .connected: "Connecté"
        case .failed: "Erreur"
        }
    }
}

/// Ligne d'une famille de réglages : icône colorée, intitulé, valeur actuelle, puis sa page.
struct SettingsLink<Destination: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let soft: Color
    let value: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            SettingsRow(title: title, symbol: symbol, color: color, soft: soft, value: value)
        }
    }
}

/// Contenu d'une ligne de réglages : pastille colorée, titre et valeur (aussi la liste de l'onglet Autre).
struct SettingsRow: View {
    let title: String
    let symbol: String
    let color: Color
    let soft: Color
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.bold())
                .foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(soft, in: RoundedRectangle(cornerRadius: 11))
            Text(title)
                .font(.body.weight(.semibold))
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

/// Page d'une famille de réglages, avec le bouton « OK » qui ferme le pavé numérique.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var keyboardVisible = false

    var body: some View {
        Form { content() }
            .themedList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // Le pavé numérique n'a pas de touche « OK » et recouvre la barre d'onglets.
            // Le bouton va dans la barre de navigation : la barre au-dessus du clavier
            // ne s'affiche pas de façon fiable dans un TabView.
            .scrollDismissesKeyboard(.interactively)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
            .toolbar {
                if keyboardVisible {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("OK") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .bold()
                    }
                }
            }
    }
}
