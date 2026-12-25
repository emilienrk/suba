import SubaCore
import SubaUI
import SwiftUI
import UniformTypeIdentifiers

/// A page of settings, with the cards of macOS.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(Client.self) private var client
    /// That of the page, which is pulled down on an iPhone.
    @Environment(\.refresh) private var refresh

    var body: some View {
        Form { content.buttonStyle(FormButtonStyle()) }
            .formStyle(.grouped)
            .switches()
            .progressViewStyle(SmallProgressStyle())
            .offlineBanner(client)
            .frame(minWidth: 440, minHeight: 280)
            .toolbar {
                if let refresh {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Actualiser", systemImage: "arrow.clockwise") { Task { await refresh() } }.keyboardShortcut("r").help("Actualiser")
                    }
                }
            }
    }
}

/// As wide as its words, whatever the row leaves to it.
private struct FormButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Button(configuration).buttonStyle(.bordered).fixedSize() }
}

struct SmallProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View { ProgressView(configuration).controlSize(.small) }
}

extension View {
    /// Asks where a file goes. `onDone`: the app has no more use for it.
    func handsOver(_ file: Binding<URL?>, onDone: @escaping () -> Void) -> some View { modifier(SaveAs(file: file, onDone: onDone)) }
}

private struct SaveAs: ViewModifier {
    @Binding var file: URL?
    let onDone: () -> Void
    @State private var errand = Errand()

    private struct Copy: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            // Without a name, SwiftUI throws an exception when the user has chosen where.
            FileRepresentation(exportedContentType: .gzip) { SentTransferredFile($0.url) }.suggestedFileName { $0.url.lastPathComponent }
        }
    }

    func body(content: Content) -> some View {
        content
            .fileExporter(
                isPresented: Binding { file != nil } set: { if !$0 { file = nil } }, item: file.map(Copy.init), contentTypes: [.gzip],
                defaultFilename: file?.lastPathComponent
            ) { result in
                if case .failure(let error) = result { errand.problem = error.words() }
                onDone()
            } onCancellation: { onDone() }
            .alert(errand)
    }
}
