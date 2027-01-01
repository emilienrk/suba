import SubaCore
import SubaUI
import SwiftUI
import UniformTypeIdentifiers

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
        LockGate(isLocked: model.conversation?.locked == true) { ChatView(model: model, reveal: destination.message) }
    }
}

/// A conversation that is open.
struct ChatView: View {
    @Bindable var model: ChatModel
    var reveal: String?
    @Environment(Router.self) private var router
    @Environment(\.appearsActive) private var isActive
    @State private var place = ListPlace()
    @State private var composerHeight: CGFloat = 60
    @State private var isShown = false
    @State private var isTargeted = false
    @State private var hasPanel = false
    @AppStorage(Preferences.asides) private var showsAsides = false

    var body: some View {
        GeometryReader { geometry in
            MessageList(model: model, place: place, top: geometry.safeAreaInsets.top, bottom: composerHeight)
                .ignoresSafeArea(edges: .vertical)  // not under the sidebar
                // Behind the toolbar, a bubble would leave a blur in its color. Not the background of the toolbar itself: it goes over the sidebar too.
                .overlay(alignment: .top) { background.frame(height: geometry.safeAreaInsets.top).ignoresSafeArea(edges: .top).allowsHitTesting(false) }
                .accessibilitySortPriority(1)  // before the field
        }
        .overlay { if model.isIncognito, model.isEmpty { IncognitoWelcome().allowsHitTesting(false) } }
        .overlay(alignment: .bottom) { bar }
        .offlineBanner(model.client)
        .background(background)
        .overlay { if isTargeted { DropHint() } }
        .onDrop(of: [.fileURL, .image, .movie], isTargeted: $isTargeted, perform: model.attachments.add(dropped:))
        .navigationTitle(model.isIncognito ? String(localized: "Incognito") : model.conversation?.name ?? String(localized: "Nouvelle discussion"))
        .navigationSubtitle(subtitle)
        .toolbar { ToolbarItemGroup(placement: .primaryAction) { tools } }
        .inspector(isPresented: $hasPanel) { ChatPanel(model: model).inspectorColumnWidth(min: 260, ideal: 300, max: 380) }
        .onChange(of: showsAsides) { model.asidesChanged() }
        .onChange(of: model.isDetailed || model.isSearching, initial: true) { _, isWanted in
            // At once: each frame of its animation would give the messages another width, and all their heights again.
            var atOnce = Transaction()
            atOnce.disablesAnimations = true
            withTransaction(atOnce) { hasPanel = isWanted }
        }
        .onChange(of: hasPanel) { if !hasPanel { (model.isDetailed, model.isSearching) = (false, false) } }
        .modifier(ChatDialogs(model: model))
        .opensFiles(with: model.opener, onReply: { model.propose($1) }, onChange: { model.attachments.add($0) })
        .focusedSceneValue(\.chat, model)
        .onAppear { (isShown, router.turned) = (true, nil) }
        .onDisappear { isShown = false; model.draft.save() }
        .onChange(of: [isShown && (isActive || Presence.shared.isInSight) && !Presence.shared.isAway && !Presence.shared.isIdle, isActive], initial: true) {
            model.setVisible($1[0], isInFront: $1[1])
        }
        .task(id: reveal) { if let reveal { await model.reveal(reveal) } }
        .task(id: model.client.isConnected) { if model.client.isConnected { await model.client.loadBackends() } }
        .onChange(of: router.proposed, initial: true) {
            guard let proposed = router.proposed, proposed.conversation == model.id else { return }
            model.propose(proposed.text)
            router.proposed = nil
        }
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

    private var background: Color { model.isIncognito ? Palette.incognito : Palette.background }

    /// The messages fade behind it.
    private var bar: some View {
        Composer(model: model)
            .padding(.top, 14)
            .background { LinearGradient(colors: [background.opacity(0), background], startPoint: .top, endPoint: .center) }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { composerHeight = $0 }
            .overlay(alignment: .top) { newest.offset(y: -26) }
    }

    @ViewBuilder private var tools: some View {
        if model.isNew {
            Toggle(isOn: Binding { model.isIncognito } set: { _ in turn() }) { Label { Text("Discussion privée") } icon: { Icon.ghost.sized(18) } }
                .disabled(!model.canTurn)
                .help("Incognito")
                .accessibilityIdentifier("incognito")
        }
        Button {
            (model.isDetailed, model.isSearching) = (!model.isDetailed, false)
        } label: {
            AvatarView(model.agent?.avatar, size: 24)
                .overlay { if let share = model.conversation?.context?.share { ContextRing(share: share).padding(-4) } }
                .frame(width: 32, height: 32)
        }
        .help("Détails")
        .accessibilityLabel("Détails")
        .accessibilityIdentifier("details")
    }

    /// Private or not any more, with what was being written.
    private func turn() {
        guard let turned = model.turned() else { return }
        router.turned = turned
        router.discussions = [Router.Chat(id: turned.id, agent: turned.choice.agent, isIncognito: turned.isIncognito)]
    }

    private var subtitle: String {
        if model.isIncognito { return String(localized: "Effacée quand tu quittes") }
        return model.agent?.name ?? ""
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

/// Over the conversation, while something is dragged on it.
private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(Palette.background.opacity(0.7), in: .rect(cornerRadius: 20))
            .overlay { Label("Joindre au message", systemImage: "paperclip").font(.title3.weight(.semibold)) }
            .padding(12)
            .allowsHitTesting(false)
    }
}

extension Attachments {
    /// Files as they are, and the pictures of another app, which have no file.
    func add(dropped providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in self.add(chosen: [url]) }
                }
            } else if let type = [UTType.movie, .image].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
                Task { if let file = try? await PickedFile.load(provider, type) { add(pasted: [file]) } }
            }
        }
        return !providers.isEmpty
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
