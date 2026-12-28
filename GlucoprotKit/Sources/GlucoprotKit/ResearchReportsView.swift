import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Configuration › Recherche (V106, lot J) : rapports calculés sur le Mac, consultés en lecture seule.
/// Aucune action de cette page ne touche au traitement, aux réglages ou à la pompe.
struct ResearchReportsView: View {
    var store = ResearchReportStore.standard
    @State private var reports: [ResearchReport] = []
    @State private var importing = false
    @State private var message: String?
    @State private var removal: ResearchReport?

    private static let types: [UTType] = [.plainText, .pdf] + [UTType(filenameExtension: "md")].compactMap { $0 }

    var body: some View {
        List {
            Section {
                Text("Les rapports de recherche sont calculés sur le Mac, sur une copie des données. Cette page les affiche en lecture seule : rien ici ne modifie le traitement, les réglages ni la pompe.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
            Section {
                if reports.isEmpty {
                    Text("Aucun rapport sur cet iPhone pour l’instant.")
                        .foregroundStyle(Theme.muted)
                }
                ForEach(reports) { report in
                    NavigationLink {
                        ResearchReportView(report: report, store: store)
                    } label: {
                        ResearchReportRow(report: report)
                    }
                    .swipeActions {
                        Button("Retirer") { removal = report }.tint(Theme.danger)
                    }
                }
                Button {
                    importing = true
                } label: {
                    Label("Ajouter un rapport", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Rapports")
            } footer: {
                Text("Un rapport ajouté est une copie : l’original reste sur le Mac. Formats acceptés : texte (.md, .txt) et PDF, 5 Mo au plus.")
            }
            if let message {
                Section {
                    Text(message).foregroundStyle(Theme.warning)
                }
            }
        }
        .themedList()
        .navigationTitle("Recherche")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            add(result)
        }
        .confirmationDialog("Retirer ce rapport de l’iPhone ?",
                            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { report in
            Button("Retirer « \(report.title) »", role: .destructive) { remove(report) }
            Button("Annuler", role: .cancel) {}
        } message: { _ in
            Text("La copie présente sur cet iPhone est effacée. L’original reste sur le Mac.")
        }
    }

    private func reload() { reports = store.reports() }

    private func add(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else {
            message = "Le fichier n’a pas pu être ouvert : aucun rapport ajouté."
            return
        }
        var problems: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try store.add(from: url)
            } catch let error as ResearchReportStore.ImportError {
                problems.append("« \(url.lastPathComponent) » : " + error.message)
            } catch {
                problems.append("« \(url.lastPathComponent) » : " + ResearchReportStore.ImportError.unreadable.message)
            }
        }
        message = problems.isEmpty ? nil : problems.joined(separator: "\n")
        reload()
    }

    private func remove(_ report: ResearchReport) {
        do {
            try store.remove(report)
            message = nil
        } catch {
            message = "« \(report.title) » n’a pas pu être retiré."
        }
        removal = nil
        reload()
    }
}

/// Ligne d'un rapport : titre, date du calcul, fraîcheur des données.
struct ResearchReportRow: View {
    let report: ResearchReport

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(report.title)
                .font(.body.weight(.semibold))
            Text(report.generatedText)
                .font(.caption)
                .foregroundStyle(Theme.muted)
            Text(report.dataThroughText(now: .now))
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 2)
    }
}

/// Un rapport : ce que son en-tête dit de lui, puis son contenu, sans aucune action.
struct ResearchReportView: View {
    let report: ResearchReport
    let store: ResearchReportStore
    @State private var text: String?
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Text(report.generatedText)
                Text(report.dataThroughText(now: .now))
                Text("Provenance : " + report.sourceText)
                Text(report.gaps.map { "Lacunes signalées : " + $0 } ?? "Aucune lacune signalée par le rapport.")
                Text("Copié sur cet iPhone le " + ResearchReport.dayTime(report.imported))
                    .foregroundStyle(Theme.muted)
            } header: {
                Text("Ce rapport")
            } footer: {
                Text("Lecture seule. Ce rapport décrit un calcul fait sur le Mac : il ne change rien au traitement.")
            }
            .font(.subheadline)
            Section("Contenu") {
                switch report.kind {
                case .pdf:
                    ResearchPDF(url: store.url(of: report))
                        .frame(height: 520)
                case .text:
                    if let text {
                        Text(text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    } else if loaded {
                        Text("Ce rapport est illisible.")
                            .foregroundStyle(Theme.warning)
                    }
                }
            }
        }
        .themedList()
        .navigationTitle(report.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            text = store.text(of: report)
            loaded = true
        }
    }
}

/// Pages d'un rapport PDF, sans outil d'annotation.
private struct ResearchPDF: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}
