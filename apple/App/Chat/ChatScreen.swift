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
    @AppStorage(Preferences.asides) private var showsAsides = false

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
            .opensFiles(with: model.opener, onReply: { model.propose($1) }, onChange: { model.attachments.add($0) })
            .onChange(of: router.proposed, initial: true) {
                guard let proposed = router.proposed, proposed.conversation == model.id else { return }
                model.propose(proposed.text)
                router.proposed = nil
            }
            .onChange(of: showsAsides) { model.asidesChanged() }
            .modifier(ChatDialogs(model: model, isElsewhere: model.isDetailed))
            .sheet(isPresented: $model.isSearching) { ChatSearch(model: model) }
            .sheet(isPresented: $model.isDetailed) { DetailsSheet(model: model) }
            .onChange(of: model.next) {
                guard let next = model.next else { return }
                (model.next, model.isDetailed) = (nil, false)
                if next.id == model.id { router.coming = model.attachments.kept() }
                router.discussions = [next]
            }
            .onChange(of: model.opened) {
                guard let opened = model.opened else { return }
                model.opened = nil
                router.open(subAgent: opened)
            }
            .onChange(of: model.isOver) { if model.isOver { router.leave(model.id) } }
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
        return "\(agent.name) · \(model.modelName)"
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
                    closeKeyboard()
                    model.isSearching = true
                }
                .disabled(model.isEmpty)
                RenameButton(conversation: model.conversation, renamed: $renamed)
                if !model.isSubAgent { HandOverMenu(agent: model.choice.agent) { model.change(ConversationChanges(agent: $0)) } }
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
