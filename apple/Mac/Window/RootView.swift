import SubaCore
import SubaUI
import SwiftUI

struct RootView: View {
    let app: AppModel
    @AppStorage(Preferences.theme) private var theme = Preferences.Theme.system
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if let client = app.client {
                MainView(router: app.router, window: .shared)
                    .environment(client)
                    .environment(app.router)
                    .onChange(of: client.isRemoved) { if client.isRemoved { Task { await app.unpair(.removed) } } }
                    .id(ObjectIdentifier(client))
            } else {
                PairScreen(app: app)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .environment(app)
        .onOpenURL { app.open($0) }
        .onAppear { app.router.showsSettings = { openSettings() } }
        .onChange(of: theme, initial: true) { NSApp.appearance = theme.appearance }
        .alert("Ce Mac est déjà relié", isPresented: Bindable(app).isAlreadyPaired) {} message: {
            Text("Délie-le d’abord dans Réglages, Serveur, pour le relier à un autre serveur.")
        }
    }
}

struct MainView: View {
    let router: Router
    @Bindable var window: WindowState
    @Environment(Client.self) private var client

    var body: some View {
        NavigationSplitView(columnVisibility: $window.columns) {
            Sidebar(window: window).navigationSplitViewColumnWidth(min: 230, ideal: 290, max: 420)
        } detail: {
            detail
        }
        .renaming($window.renamed)
        .deleting($window.deleted) { window.leaveDeleted(router) }
        .asksForLostVoice()
        .task(id: client.isConnected) { if client.isConnected { await client.loadBackends() } }
        .onChange(of: router.tab) { if router.tab != .discussions { forgetIncognito() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
            if ($0.object as? NSWindow)?.identifier?.rawValue == SubaMacApp.window { forgetIncognito() }
        }
    }

    /// The user leaves it: the server forgets it, once its screen is gone.
    private func forgetIncognito() {
        if router.discussions.last?.isIncognito == true { router.discussions = [] }
    }

    @ViewBuilder private var detail: some View {
        switch router.tab {
        case .tasks: TasksScreen()
        case .files: FilesScreen(window: window)
        case .discussions, .settings:
            // The runs of a task, then one of them.
            NavigationStack(path: Binding { Array(router.discussions.dropFirst()) } set: { router.discussions = router.discussions.prefix(1) + $0 }) {
                Group { if let first = router.discussions.first { first.screen } else { nothing } }
                    .navigationDestination(for: Router.Chat.self) { $0.screen }
            }
        }
    }

    private var nothing: some View {
        Text("Aucune discussion ouverte")
            .font(.title3)
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Palette.background.ignoresSafeArea() }
            .offlineBanner(client)
            .navigationTitle("Suba")
    }
}
