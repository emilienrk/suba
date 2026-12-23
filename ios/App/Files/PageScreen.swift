import SafariServices
import SubaCore
import SubaUI
import SwiftUI
import WebKit

/// A page of an agent, on the whole screen. See `PageSandbox` for what it cannot do.
struct PageScreen: View {
    let file: File
    /// On this iPhone.
    let url: URL
    /// For the field of the conversation: the user sends it, or not.
    let onReply: (String) -> Void
    let onChange: () -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var sandbox: PageSandbox?
    @State private var hasFailed = false
    @State private var link: Link?
    /// What the page says without having been touched: it waits for the user.
    @State private var proposal: String?

    private struct Link: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        NavigationStack {
            content
                .background(Palette.background)
                .safeAreaInset(edge: .bottom, spacing: 0) { bar }
                .navigationTitle(file.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Fermer", systemImage: "chevron.left") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) { ShareLink("Partager", item: url) }
                }
        }
        .tint(Palette.text)  // the page has the colors
        .task {
            guard sandbox == nil else { return }
            do { try await open() } catch { hasFailed = true }
        }
        .onDisappear { sandbox?.close() }
        .sheet(item: $link) { SafariView(url: $0.url).ignoresSafeArea() }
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
        } else if let sandbox {
            PageView(sandbox: sandbox)
                .clipShape(.rect(cornerRadius: 22))
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Palette.line).allowsHitTesting(false) }  // white on white
                .padding(.horizontal, 12)
                .accessibilityIdentifier("page")
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var bar: some View {
        VStack(spacing: 10) {
            if let proposal {
                Button { answer(proposal) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mettre cette réponse dans la discussion").font(.subheadline.weight(.semibold))
                        Text(verbatim: proposal).font(.footnote).foregroundStyle(Palette.muted).lineLimit(2)
                    }
                    .foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .background(Palette.card, in: .rect(cornerRadius: 20))
                .accessibilityIdentifier("proposal")
            }
            Button {
                dismiss()
                onChange()
            } label: {
                Text("Demander une modification").font(.callout.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glass)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func open() async throws {
        let sandbox = try await PageSandbox(page: url, id: file.id, server: client.api.pairing.url)
        sandbox.onLink = { if link == nil { link = Link(url: $0) } }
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

private struct PageView: UIViewRepresentable {
    let sandbox: PageSandbox

    func makeUIView(context: Context) -> WKWebView {
        sandbox.view.scrollView.contentInsetAdjustmentBehavior = .never
        return sandbox.view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// Safari, in the app: with its address, which the page cannot hide.
private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
