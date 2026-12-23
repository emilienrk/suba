import SubaCore
import SubaUI
import SwiftUI

struct ChatScreen: View {
    let destination: Router.Chat
    @Environment(Client.self) private var client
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
        let model = lazy.get { ChatModel(id: destination.id, agent: destination.agent, client: client) }
        // Followed while it is open: another device may lock it in the middle of a reading.
        LockGate(isLocked: model.conversation?.locked == true) {
            ChatView(model: model, reveal: destination.message)
        }
    }
}

/// A conversation that is open.
struct ChatView: View {
    let model: ChatModel
    var reveal: String?
    @Environment(\.scenePhase) private var phase
    @State private var isShown = false

    var body: some View {
        MessageList(model: model)
            .ignoresSafeArea()
            .offlineBanner(model.client)
            .navigationTitle(model.conversation?.title ?? String(localized: "Nouvelle discussion"))
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AvatarView(model.agent?.avatar) }.sharedBackgroundVisibility(.hidden)
            }
            .toolbarVisibility(.hidden, for: .tabBar)
            .onAppear { isShown = true }
            .onDisappear { isShown = false; model.draft.save() }
            .onChange(of: isShown && phase == .active, initial: true) { model.setVisible($1) }
            .task(id: reveal) { if let reveal { await model.reveal(reveal) } }
    }

    private var subtitle: String {
        let agent = model.agent
        let backend = model.conversation?.backend ?? model.choice.backend ?? agent?.backend
        return [agent?.name, backend.map(Backend.name)].compactMap(\.self).joined(separator: " · ")
    }
}

extension Backend {
    /// Before the server gives its own words, with `GET /backends`.
    static func name(_ id: String) -> String {
        ["claude": "Claude", "codex": "Codex", "agy": "Antigravity"][id] ?? id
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
