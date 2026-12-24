import PhotosUI
import SubaCore
import SubaUI
import SwiftUI
import UniformTypeIdentifiers

/// The + at the left of the field, and all that it opens.
struct AttachButton: View {
    let attachments: Attachments
    @State private var opened: Opened?
    @State private var isChoosingPhotos = false
    @State private var isChoosingFiles = false
    @State private var photos: [PhotosPickerItem] = []

    private enum Opened: String, Identifiable {
        case camera, scanner
        var id: Self { self }
    }

    var body: some View {
        Menu {
            Button("Photo ou vidéo", systemImage: "photo") { isChoosingPhotos = true }
            Button("Appareil photo", systemImage: "camera") { opened = .camera }.disabled(!CameraView.isThere)
            Button("Scanner un document", systemImage: "document.viewfinder") { opened = .scanner }.disabled(!ScannerView.isThere)
            Button("Fichier", systemImage: "folder") { isChoosingFiles = true }
            Button("Position", systemImage: "location") { attachments.addPlace() }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .menuOrder(.fixed)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Joindre une photo, une vidéo ou un fichier")
        .accessibilityIdentifier("attach")
        // It would come back over the field as they close.
        .onChange(of: opened != nil || isChoosingPhotos || isChoosingFiles) { if $1 { UIApplication.shared.closeKeyboard() } }
        .photosPicker(isPresented: $isChoosingPhotos, selection: $photos, maxSelectionCount: 20, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            attachments.add(photos)
            photos = []
        }
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attachments.add(chosen: urls) }
        }
        .fullScreenCover(item: $opened) { opened in
            switch opened {
            case .camera: CameraView { attachments.add(taken: $0) }.ignoresSafeArea()
            case .scanner: ScannerView { attachments.add($0) }.ignoresSafeArea()
            }
        }
        .alert("Suba n’a pas accès à ta position", isPresented: Bindable(attachments).isLocationRefused) {
            Button("Ouvrir les réglages") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Autorise-la dans les réglages de ton iPhone pour la donner à un agent.")
        }
        .alert("Ta position est introuvable", isPresented: Bindable(attachments).isLocationUnknown) {} message: {
            Text("Réessaie dehors, ou dans un instant.")
        }
    }
}

extension View {
    /// For the text field: « Coller » takes a picture of the clipboard too.
    func pastesPictures(into attachments: Attachments) -> some View {
        pasteDestination(for: PickedFile.self) { attachments.add(pasted: $0) }
    }
}
