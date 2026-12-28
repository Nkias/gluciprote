import SwiftUI
import UIKit
import XCTest
@testable import GlucoprotKit

/// Les écrans du lot HI (V106) s'affichent dans le simulateur, sans Loop. Chaque image est jointe au résultat des
/// essais sous le nom « V106-lotHI-… ». Données fictives seulement.
final class LotHIScreensRenderTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        return calendar
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2030, month: 6, day: 20, hour: 15)) ?? .distantPast }

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    /// Une mesure fictive toutes les 5 minutes sur les 40 jours entiers avant aujourd'hui, sauf trois jours sans
    /// mesure (du 25e au 22e jour avant aujourd'hui).
    private func readings() -> [GlucoseReading] {
        let end = calendar.startOfDay(for: now)
        let pattern: [Double] = [62, 95, 110, 150, 185, 260]
        let hole = -25.0 * 86_400 ..< -22.0 * 86_400
        return stride(from: -40.0 * 86_400, to: 0, by: 300).enumerated().compactMap { index, offset in
            guard !hole.contains(offset) else { return nil }
            return GlucoseReading(date: end.addingTimeInterval(offset), mgdl: pattern[(index / 12) % pattern.count],
                                  source: index % 2 == 0 ? .loop : .libre)
        }
    }

    /// Affiche `content` dans une fenêtre, joint l'image au résultat et vérifie qu'elle existe.
    @MainActor
    private func render(_ name: String, _ store: Store, height: CGFloat = 1100,
                        @ViewBuilder _ content: () -> some View) async throws {
        let root = NavigationStack { content() }
            .environment(store)
            .environment(\.locale, Locale(identifier: "fr_FR"))
        let host = UIHostingController(rootView: root)
        let bounds = CGRect(x: 0, y: 0, width: 390, height: height)
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 400_000_000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            host.view.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "V106-lotHI-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertNotNil(image.cgImage, name)
    }

    /// Chaque écran s'affiche sans Loop, avec ce que contient le magasin de données du simulateur.
    @MainActor
    func testScreensRenderWithoutLoop() async throws {
        let store = Store()
        try await render("Reglages-section-Suivi", store, height: 500) { List { LotHISettingsSection() }.themedList() }
        try await render("Suivi-14-30-90", store) { FollowUpView() }
        try await render("Qualite-des-donnees", store) { DataQualityView() }
        try await render("Tracabilite", store) { TraceabilityView() }
        try await render("Journal-d-incidents", store) { IncidentsView() }
        try await render("Bilans-medicaux", store, height: 1600) { MedicalFollowUpView() }
        try await render("Bilans-medicaux-saisie", store, height: 700) { MedicalEntryForm() }
    }

    /// Suivi sur 14, 30 et 90 jours : 14 jours complets, 30 jours avec une interruption, 90 jours partiels.
    @MainActor
    func testFollowUpPartsRenderWithFictitiousData() async throws {
        let measured = readings()
        let periods = FollowUpStats.periods.map {
            FollowUpStats.make(days: $0, now: now, calendar: calendar, readings: measured)
        }
        XCTAssertEqual(periods.map(\.status), [.sufficient, .sufficient, .partial])
        // Cas les plus étroits du tableau, dans l'unité au titre le plus long : aucune mesure sur 14 et 30 jours,
        // puis aucune mesure du tout. Les titres de ligne doivent rester entiers.
        let old = measured.filter { $0.date < now.addingTimeInterval(-32 * 86_400) }
        let mixed = FollowUpStats.periods.map { FollowUpStats.make(days: $0, now: now, calendar: calendar, readings: old) }
        let empty = FollowUpStats.periods.map { FollowUpStats.make(days: $0, now: now, calendar: calendar, readings: []) }
        XCTAssertEqual(mixed.map(\.status), [.noData, .noData, .partial])
        try await render("Suivi-tableaux-etroits", Store(), height: 900) {
            List {
                FollowUpTableSection(periods: mixed, unit: .mmol)
                FollowUpTableSection(periods: empty, unit: .mmol)
            }
            .themedList()
        }
        try await render("Suivi-donnees-fictives", Store(), height: 1500) {
            List {
                FollowUpTableSection(periods: periods, unit: .mgdl)
                FollowUpTableSection(periods: periods, unit: .gl)
                ForEach(periods, id: \.days) { FollowUpSection(stats: $0) }
            }
            .themedList()
        }
    }

    /// Qualité et provenance : une mesure ancienne, une saisie, l'insuline active, la prévision et les périodes
    /// sans mesure, dont celle qui dure encore.
    @MainActor
    func testDataQualityPartsRenderWithFictitiousData() async throws {
        let measured = readings() + [GlucoseReading(date: ago(60), mgdl: 104, source: .manual)]
        let values = [DataQuality.lastSensor(measured, now: now), DataQuality.lastFinger(measured, now: now)]
        let insulin = DataQuality.insulinOnBoard(1.25, askedAt: now)
        let forecast = DataQuality.forecast((start: ago(2), interval: 300, mgdl: (0..<40).map { 120 + Double($0) }), now: now)
        let gaps = DataQuality.gaps(measured, now: now, days: 30)
        XCTAssertEqual(gaps.first?.ongoing, true)
        try await render("Qualite-donnees-fictives", Store()) {
            List {
                Section("Dernières glycémies") { ForEach(values) { SourcedValueRow(item: $0, unit: .mgdl) } }
                Section("Insuline active et prévision de Loop") {
                    SourcedValueRow(item: insulin, unit: nil)
                    ForEach(forecast) { SourcedValueRow(item: $0, unit: .gl) }
                }
                Section("Périodes sans mesure") { ForEach(gaps) { Text(DataQualityView.text($0)).font(.footnote) } }
            }
            .themedList()
        }
    }

    /// Journal d'incidents : une ligne de chaque rubrique sauf les messages, les limites de Loop et une ligne
    /// donnée en texte.
    @MainActor
    func testIncidentsPartsRenderWithFictitiousData() async throws {
        var inputs = Incidents.Inputs()
        inputs.readings = readings()
        inputs.suspectIntervals = [DateInterval(start: ago(2_000), duration: 3_600)]
        inputs.sensorFaultySince = ago(10)
        inputs.pilotHistory = [PilotPeriod(start: ago(3_000), end: ago(7), label: "PDM"),
                               PilotPeriod(start: ago(7), end: now, label: "Boucle ouverte")]
        inputs.journal = .read(.init(failures: [.init(date: ago(5), text: "essai fictif")], unreadableLines: 2))
        inputs.loop = CareReportLoopData(cuts: [(start: ago(90), end: ago(60), reason: "Coupure déclarée, reprise demandée")],
                                         patchChanges: [ago(300)], sensorChanges: [ago(400)],
                                         pumpAlarmLines: ["19/06 03:10 : fin de basale fictive"],
                                         gaps: [(DateInterval(start: ago(200), end: ago(150)), "Pompe non lue"),
                                                (DateInterval(start: ago(140), end: ago(100)), "Sans boucle")],
                                         limits: ["Alarmes : non décodées"])
        let journal = Incidents.make(inputs, days: 14, now: now)
        XCTAssertEqual(Set(journal.incidents.map(\.category)), [.sensor, .pump, .data, .state])
        try await render("Incidents-donnees-fictives", Store(), height: 1700) {
            List {
                Section("Ce qui manque à ce journal") {
                    ForEach(journal.missing + journal.loopLimits, id: \.self) { Text($0).font(.footnote) }
                }
                Section("Chronologie, la plus récente d’abord") {
                    ForEach(journal.incidents) { IncidentRow(incident: $0) }
                }
                Section("Lignes que Loop donne en texte") {
                    ForEach(journal.notes) { Text($0.text).font(.subheadline) }
                }
            }
            .themedList()
        }
    }

    /// Bilans médicaux : une valeur, une borne, deux unités différentes, une tension, un texte et la chronologie.
    @MainActor
    func testMedicalPartsRenderWithFictitiousData() async throws {
        func entry(_ kind: MedicalKind, _ value: String, _ unit: String, daysAgo: Double, second: String = "",
                   bound: String? = nil) -> MedicalEntry? {
            MedicalEntry.make(kind: kind, date: now.addingTimeInterval(-daysAgo * 86_400), now: now, bound: bound, value: value,
                              secondValue: second, unit: unit, text: value, source: "Laboratoire fictif")
        }
        let entries = [entry(.hba1c, "6,8", "%", daysAgo: 2), entry(.hba1c, "52", "mmol/mol", daysAgo: 100),
                       entry(.creatinine, "80", "µmol/L", daysAgo: 2), entry(.egfr, "90", "mL/min/1,73 m²", daysAgo: 2, bound: ">"),
                       entry(.albuminCreatinine, "3", "mg/mmol", daysAgo: 2, bound: "<"),
                       entry(.bloodPressure, "120", "mmHg", daysAgo: 1, second: "80"),
                       entry(.qualityOfLife, "Note fictive : bonne semaine.", "", daysAgo: 1),
                       entry(.mriReport, "Compte rendu fictif, recopié tel quel.", "", daysAgo: 30)].compactMap { $0 }
        XCTAssertEqual(entries.count, 8)
        let inputs = MedicalFollowUp.Inputs(entries: entries, readings: readings())
        let paris = calendar
        let chronology = MedicalFollowUp.chronology(inputs, calendar: paris)
        try await render("Bilans-donnees-fictives", Store(), height: 2000) {
            List {
                ForEach(MedicalFollowUp.blocks(inputs), id: \.title) { MedicalBlockSection(block: $0) }
                Section("Chronologie et périodes glycémiques") {
                    ForEach(Array(chronology.enumerated()), id: \.offset) { _, row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(MedicalFollowUp.day(row.date, paris)) : \(row.title)").font(.subheadline)
                            Text(MedicalFollowUp.context(row.stats, unit: .gl, calendar: paris)).font(.caption)
                        }
                    }
                }
            }
            .themedList()
        }
    }
}
