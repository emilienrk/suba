import SubaCore
import SubaUI
import SwiftUI
import WebKit

/// A page of an agent, in a sheet almost as large as the window. See `PageSandbox` for what it cannot do.
struct PageScreen: View {
    let file: File
    /// On this Mac.
    let url: URL
    /// For the field of the conversation: the user sends it, or not.
    let onReply: (String) -> Void
    let onChange: () -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var sandbox: PageSandbox?
    @State private var hasFailed = false
    /// What the page says without having been touched: it waits for the user.
    @State private var proposal: String?
    @State private var size = NSApp.mainWindow?.contentLayoutRect.size ?? CGSize(width: 1080, height: 760)

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            content
            if let proposal { propose(proposal) }
        }
        .frame(minWidth: 560, idealWidth: max(size.width - 80, 560), maxWidth: .infinity,
               minHeight: 380, idealHeight: max(size.height - 40, 380), maxHeight: .infinity)
        .background(Palette.background)
        .task {
            guard sandbox == nil else { return }
            do { try await open() } catch { hasFailed = true }
        }
        .onDisappear { sandbox?.close() }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
            Text(verbatim: file.title).font(.headline).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            ShareLink("Partager", item: url).labelStyle(.iconOnly).help("Partager")
            Button("Demander une modification") {
                dismiss()
                onChange()
            }
        }
        .padding(12)
    }

    @ViewBuilder private var content: some View {
        if hasFailed {
            ContentUnavailableView {
                Label("Cette page s’est arrêtée", systemImage: "doc.richtext")
            } actions: {
                Button("Recharger") {
                    hasFailed = false
                    if let sandbox { sandbox.load() } else { Task { do { try await open() } catch { hasFailed = true } } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let sandbox {
            PageView(view: sandbox.view)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func propose(_ text: String) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(verbatim: text).foregroundStyle(Palette.muted).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button("Mettre cette réponse dans la discussion") { answer(text) }.buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
    }

    private func open() async throws {
        let sandbox = try await PageSandbox(page: url, id: file.id, server: client.api.pairing.url)
        sandbox.onLink = { NSWorkspace.shared.open($0) }
        sandbox.onCrash = { hasFailed = true }
        sandbox.onReply = { reply in
            if reply.isAsked { answer(reply.text) } else { proposal = reply.text }
        }
        self.sandbox = sandbox
    }

    private func answer(_ text: String) {
        sandbox?.close()  // the first answer is the one
        dismiss()
        onReply(text)
    }
}

private struct PageView: NSViewRepresentable {
    let view: WKWebView

    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
