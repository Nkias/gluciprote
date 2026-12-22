import SwiftUI
import PhotosUI
import UIKit

/// État du bouton « Photo assiette » de l'accueil (v99 points 31 à 33).
enum PlatePhotoButtonState: Equatable {
    /// Le choix de la source s'ouvre.
    case enabled
    /// IA non branchée : le bouton explique que l'analyse demande une IA (Claude ou OpenAI) et ouvre Configuration › IA.
    case needsAI
    /// Ni appareil photo ni photothèque : rien à proposer.
    case disabled

    /// Effet d'un appui sur le bouton ; nil quand il est grisé.
    enum Tap: Equatable {
        /// Choix de la source, puis analyse de l'assiette entière.
        case chooseSource
        /// Message qui explique comment brancher Claude.
        case explainNeedsAI
    }

    var tap: Tap? {
        switch self {
        case .enabled: .chooseSource
        case .needsAI: .explainNeedsAI
        case .disabled: nil
        }
    }

    static func state(cameraAvailable: Bool, libraryAvailable: Bool, claudeConnected: Bool) -> Self {
        guard cameraAvailable || libraryAvailable else { return .disabled }
        return claudeConnected ? .enabled : .needsAI
    }

    static func current(settings: Settings) -> Self {
        state(cameraAvailable: UIImagePickerController.isSourceTypeAvailable(.camera),
              libraryAvailable: UIImagePickerController.isSourceTypeAvailable(.photoLibrary),
              claudeConnected: AIConfig.current(settings) != nil)
    }
}

/// Les trois sources d'une photo d'assiette, comme dans Aliments : prendre une photo, photothèque, ancienne analyse.
/// La photothèque suit la même analyse qu'une photo prise (plusieurs plats, vue de côté), résultat ajouté au repas.
private struct PlatePhotoSources: ViewModifier {
    @Binding var isPresented: Bool
    var onCamera: () -> Void
    var onImage: (UIImage) -> Void
    @State private var library = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var history = false
    @State private var libraryError = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Photo de l'assiette", isPresented: $isPresented, titleVisibility: .visible) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Prendre une photo", action: onCamera)
                }
                if UIImagePickerController.isSourceTypeAvailable(.photoLibrary) {
                    Button("Choisir dans mes photos") { library = true }
                }
                if !PlateHistory.entries.isEmpty {
                    Button("Reprendre une analyse déjà faite") { history = true }
                }
                Button("Annuler", role: .cancel) {}
            }
            .photosPicker(isPresented: $library, selection: $libraryItem, matching: .images)
            .onChange(of: libraryItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let photo = UIImage(data: data) {
                        onImage(photo)
                    } else {
                        libraryError = true
                    }
                    libraryItem = nil
                }
            }
            .alert("Photo illisible", isPresented: $libraryError) { Button("OK") {} } message: {
                Text("Cette photo n'a pas pu être ouverte.")
            }
            .sheet(isPresented: $history) {
                PlateHistoryPicker { history = false; onImage($0) }
            }
    }
}

/// Analyses d'assiette déjà faites, avec leur photo.
private enum PlateHistory {
    static var entries: [ClaudeEntry] { ClaudeHistory.shared.withImages.filter { $0.kind == .plate } }
}

private struct PlateHistoryPicker: View {
    @Environment(\.dismiss) private var dismiss
    var onPick: (UIImage) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(PlateHistory.entries.prefix(30)) { entry in
                        if let photo = ClaudeHistory.shared.image(for: entry) {
                            Button { onPick(photo) } label: {
                                Image(uiImage: photo)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(height: 100)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Analyses déjà faites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
        }
    }
}

extension View {
    /// Choix de la source d'une photo d'assiette : appareil photo, photothèque ou analyse déjà faite.
    func platePhotoSources(isPresented: Binding<Bool>, onCamera: @escaping () -> Void, onImage: @escaping (UIImage) -> Void) -> some View {
        modifier(PlatePhotoSources(isPresented: isPresented, onCamera: onCamera, onImage: onImage))
    }
}
