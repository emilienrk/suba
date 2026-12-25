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
        ChatView(model: model, reveal: destination.message)
    }
}

/// A conversation that is open.
struct ChatView: View {
    @Bindable var model: ChatModel
    var reveal: String?
    @Environment(Router.self) private var router
    @State private var place = ListPlace()
    @State private var composerHeight: CGFloat = 60

    var body: some View {
        GeometryReader { geometry in
            MessageList(model: model, place: place, top: geometry.safeAreaInsets.top, bottom: composerHeight).ignoresSafeArea()
        }
        .overlay(alignment: .bottom) {
            Composer(model: model).onGeometryChange(for: CGFloat.self, of: \.size.height) { composerHeight = $0 }
                .overlay(alignment: .top) { newest.offset(y: -44) }
        }
        .background(model.isIncognito ? Palette.incognito : Palette.background)
        .navigationTitle(model.isIncognito ? String(localized: "Incognito") : model.conversation?.name ?? String(localized: "Nouvelle discussion"))
        .modifier(ChatDialogs(model: model))
        .focusedSceneValue(\.chat, model)
        .task(id: reveal) { if let reveal { await model.reveal(reveal) } }
    }

    private var newest: some View {
        Button { place.goToNewest() } label: {
            Image(systemName: "chevron.down").font(.body.weight(.semibold)).frame(width: 32, height: 32).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Aller au dernier message")
        .opacity(place.isFar ? 1 : 0)
        .allowsHitTesting(place.isFar)
        .animation(.easeOut(duration: 0.2), value: place.isFar)
    }
}

extension FocusedValues {
    /// The conversation that is open, for the menus of the app.
    @Entry var chat: ChatModel?
}

private struct MessageList: NSViewControllerRepresentable {
    let model: ChatModel
    let place: ListPlace
    let top: CGFloat
    let bottom: CGFloat

    func makeNSViewController(context: Context) -> MessageListController {
        let controller = MessageListController(model: model, place: place)
        controller.setBars(top: top, bottom: bottom)
        model.open()
        return controller
    }

    func updateNSViewController(_ controller: MessageListController, context: Context) { controller.setBars(top: top, bottom: bottom) }

    static func dismantleNSViewController(_ controller: MessageListController, coordinator: ()) { controller.close() }
}
