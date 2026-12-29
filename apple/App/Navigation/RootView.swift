import SubaCore
import SubaUI
import SwiftUI

struct RootView: View {
    let app: AppModel
    @Environment(\.scenePhase) private var phase
    @AppStorage(Preferences.theme) private var theme = Preferences.Theme.system

    var body: some View {
        Group {
            if let client = app.client {
                TabsView(router: app.router)
                    .startsWithPhotos(app.router, client)
                    .keepsLastPlace(app.router, client)
                    .environment(client)
                    .environment(app.router)
                    .onChange(of: client.agents.map(\.name), initial: true) { SubaShortcuts.refresh(client.agents) }
                    .onChange(of: client.isRemoved) { if client.isRemoved { Task { await app.unpair(.removed) } } }
                    .id(ObjectIdentifier(client))
            } else {
                PairScreen(app: app)
            }
        }
        .environment(app)
        .onOpenURL { app.open($0) }
        .onAppear {
            // `-open suba://…`, for the tests: iOS asks for a confirmation before it opens a link.
            if let link = UserDefaults.standard.string(forKey: "open").flatMap(URL.init) { app.open(link) }
        }
        .onChange(of: phase, initial: true) { app.phaseChanged(phase) }
        .onChange(of: theme, initial: true) { Self.apply(theme) }
        .onChange(of: SpokenMessage.shared.state != .idle, initial: true) { _, isUnderWay in ListeningScreen.show(isUnderWay) }
        .alert("Cet iPhone est déjà relié", isPresented: Bindable(app).isAlreadyPaired) {} message: {
            Text("Délie-le d’abord dans Réglages, Serveur, pour le relier à un autre serveur.")
        }
    }

    /// On the windows: `preferredColorScheme` does not reach what UIKit presents, nor goes back to the iPhone's theme.
    private static func apply(_ theme: Preferences.Theme) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = theme.style }
        }
    }
}

struct TabsView: View {
    @Bindable var router: Router
    @Environment(Client.self) private var client
    @State private var unread = 0

    /// The first thing to do on a new server. Not over a conversation: it says so itself, and has its field there.
    private var needsEngine: Bool {
        !client.backends.isEmpty && !client.backends.contains(where: \.isReady) && !client.isOffline
            && router.shown == nil && router.settings != [.usage]
    }

    private func label(_ name: LocalizedStringKey, _ icon: Icon) -> some View { Label { Text(name) } icon: { icon.image } }

    var body: some View {
        TabView(selection: $router.tab) {
            Tab(value: Router.Tab.discussions) { DiscussionsScreen() } label: { label("Discussions", .discussions) }.badge(unread)
            Tab(value: Router.Tab.tasks) { TasksScreen().tabs(isHidden: router.tasks.last?.isTask == false) } label: { label("Tâches", .tasks) }.badge(client.tasks.over.count)
            Tab(value: Router.Tab.files) { FilesScreen() } label: { label("Fichiers", .files) }
            Tab(value: Router.Tab.settings) { SettingsScreen() } label: { label("Réglages", .settings) }
        }
        .tint(Palette.link)
        .task { do { for try await count in client.store.followingUnread() { unread = count } } catch {} }
        .tabViewBottomAccessory(isEnabled: needsEngine) { ConnectEngine { router.open(.usage) } }
        .task(id: client.isConnected) { if client.isConnected { await client.loadBackends() } }
    }
}

extension View {
    /// By the path, and not by the conversation itself: the tabs would only come back once it is wholly gone. On the whole of a
    /// tab, as this wins over what is inside.
    func tabs(isHidden: Bool) -> some View { modifier(TabsHiding(isWanted: isHidden)) }
}

/// Just after the path has changed, and not with it: when another tab was on the screen, iOS would empty the path.
private struct TabsHiding: ViewModifier {
    let isWanted: Bool
    @State private var isHidden: Bool

    init(isWanted: Bool) {
        self.isWanted = isWanted
        _isHidden = State(initialValue: isWanted)
    }

    func body(content: Content) -> some View {
        content
            .toolbarVisibility(isHidden ? .hidden : .automatic, for: .tabBar)
            .task(id: isWanted) { isHidden = isWanted }
    }
}

/// Above the tabs, while no agent can answer.
private struct ConnectEngine: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "powerplug").foregroundStyle(Palette.danger).accessibilityHidden(true)
                Text("Aucun moteur n’est connecté").foregroundStyle(Palette.text)
                Spacer(minLength: 0)
                Text("Connecter").fontWeight(.semibold).foregroundStyle(Palette.link)
            }
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)  // its height is that of iOS, as for the tabs
        .accessibilityShowsLargeContentViewer()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connect-engine")
    }
}
