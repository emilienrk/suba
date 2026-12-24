import SubaCore
import SubaUI
import SwiftUI

struct ChatScreen: View {
    let destination: Router.Chat
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var lazy = LazyModel()

    /// Made once, at the first drawing: `@State` would build another one each time that the parent is drawn.
    private final class LazyModel {
        private var model: ChatModel?

        @MainActor func get(_ make: () -> ChatModel) -> ChatModel {
            if let model { return model }
            let new = make()
            model = new
            return new
        }
    }

    var body: some View {
        let model = lazy.get { router.turned.flatMap { $0.id == destination.id ? $0 : nil } ?? ChatModel(
            id: destination.id, first: .init(agent: destination.agent ?? client.agents.first?.id ?? ""), client: client,
            attachments: destination.isIncognito
                ? Attachments(conversation: destination.id, client: client, isIncognito: true) : router.attachments(of: destination.id, client),
            isIncognito: destination.isIncognito) }
        // Followed while it is open: another device may lock it in the middle of a reading.
        LockGate(isLocked: model.conversation?.locked == true) {
            ChatView(model: model, reveal: destination.message)
        }
    }
}

/// A conversation that is open.
struct ChatView: View {
    @Bindable var model: ChatModel
    var reveal: String?
    @Environment(\.scenePhase) private var phase
    @Environment(Router.self) private var router
    @State private var isShown = false
    @State private var hasQuoted = false

    var body: some View {
        MessageList(model: model)
            .ignoresSafeArea()
            .overlay { if model.isIncognito, model.isEmpty { IncognitoWelcome().allowsHitTesting(false) } }
            .offlineBanner(model.client)
            .navigationTitle(model.isIncognito ? String(localized: "Incognito") : model.conversation?.name ?? String(localized: "Nouvelle discussion"))
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // One item, and pinned: with the largest texts, iOS would put them in a menu that does not show them.
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    HStack(spacing: 10) {
                        if model.isNew { IncognitoToggle(model: model, turn: turn) }
                        DetailsButton(model: model)
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .modifier(OwnMenu(model: model))
            .toolbarVisibility(.hidden, for: .tabBar)
            .onAppear { (isShown, router.turned) = (true, nil) }
            .onDisappear { isShown = false; model.draft.save() }
            .onChange(of: isShown && phase == .active, initial: true) { model.setVisible($1) }
            .task(id: reveal) { if let reveal { await model.reveal(reveal) } }
            .task(id: model.client.isConnected) { if model.client.isConnected { await model.client.loadBackends() } }
            .alert(model.errand, isElsewhere: model.isDetailed)
            .opensFiles(with: model.opener, onReply: { model.propose($1) }, onChange: { model.attachments.add($0) })
            .onChange(of: router.proposed, initial: true) {
                guard let proposed = router.proposed, proposed.conversation == model.id else { return }
                model.propose(proposed.text)
                router.proposed = nil
            }
            .alert("Ce fichier n’est pas parti", isPresented: Binding { model.stuck != nil } set: { if !$0 { model.stuck = nil } }, presenting: model.stuck) { file in
                Button("Réessayer") { model.client.retryUploads() }
                Button("Supprimer le message", role: .destructive) { model.takeBack(file) }
                Button("Annuler", role: .cancel) {}
            } message: { file in
                Text("Son message attend « \(file.name) » pour partir.")
            }
            .alert("Revenir à ce message ?", isPresented: Binding { model.rewinding != nil } set: { if !$0 { model.rewinding = nil } }, presenting: model.rewinding) { rewind in
                Button("Annuler", role: .cancel) {}
                Button("Supprimer", role: .destructive) { model.goBack(rewind) }
            } message: { rewind in
                let erased = Text(rewind.gone.count == 1
                    ? "1 message est effacé du serveur et de tous tes appareils, avec ses fichiers. Rien ne permet de le retrouver."
                    : "\(rewind.gone.count) messages sont effacés du serveur et de tous tes appareils, avec leurs fichiers. Rien ne permet de les retrouver.")
                rewind.text.isEmpty ? erased : Text("\(erased) Le texte de ta question revient dans le champ.")
            }
            .sheet(item: $model.selecting, onDismiss: { (model.isAsking, hasQuoted) = (hasQuoted, false) }) { row in
                SelectionSheet(text: row.words) { quote in
                    model.propose(quote)
                    hasQuoted = true
                }
            }
            .sheet(isPresented: $model.isSearching) { ChatSearch(model: model) }
            .sheet(isPresented: $model.isDetailed) { DetailsSheet(model: model) }
            .onChange(of: model.next) {
                guard let next = model.next else { return }
                (model.next, model.isDetailed) = (nil, false)
                if next.id == model.id { router.coming = model.attachments.kept() }
                router.discussions = [next]
            }
            .onChange(of: model.isOver) { if model.isOver { router.leave(model.id) } }
            // Here and not in the row, which may leave the screen while the page of the CLI is open.
            .sheet(item: $model.reconnecting) { row in
                LoginSheet(backend: row.message.backend ?? model.backend) {
                    model.retry(row)
                    Task { await model.client.loadBackends(again: true) }
                }
            }
    }

    private func turn() {
        guard let turned = model.turned() else { return }
        router.turned = turned
        var atOnce = Transaction()
        atOnce.disablesAnimations = true
        withTransaction(atOnce) {
            router.discussions = [Router.Chat(id: turned.id, agent: turned.choice.agent, isIncognito: turned.isIncognito)]
        }
    }

    private var subtitle: String {
        if model.isIncognito { return String(localized: "Effacée quand tu quittes") }
        guard let agent = model.agent else { return "" }
        return "\(agent.name) · \(Backend.name(model.backend))"
    }
}

extension Backend {
    /// Before the server gives its own words, with `GET /backends`.
    static func name(_ id: String) -> String {
        ["claude": "Claude", "codex": "Codex", "agy": "Antigravity"][id] ?? id
    }
}

private struct OwnMenu: ViewModifier {
    let model: ChatModel
    @Environment(Router.self) private var router
    @State private var renamed: Conversation?

    func body(content: Content) -> some View {
        if model.isIncognito {
            content
                .hiddenFromSwitcher()
                .onChange(of: router.tab) { if router.discussions.last?.id == model.id { router.discussions = [] } }
        } else {
            content.toolbarTitleMenu {
                Button("Rechercher dans la discussion", systemImage: "magnifyingglass") {
                    UIApplication.shared.closeKeyboard()
                    model.isSearching = true
                }
                .disabled(model.isEmpty)
                RenameButton(conversation: model.conversation, renamed: $renamed)
                HandOverMenu(agent: model.choice.agent) { model.change(ConversationChanges(agent: $0)) }
            }
            .renaming($renamed)
        }
    }
}

private struct MessageList: UIViewControllerRepresentable {
    let model: ChatModel

    func makeUIViewController(context: Context) -> MessageListController {
        let controller = MessageListController(model: model)
        model.open()
        return controller
    }

    func updateUIViewController(_ controller: MessageListController, context: Context) {}

    static func dismantleUIViewController(_ controller: MessageListController, coordinator: ()) {
        controller.close()
    }
}
