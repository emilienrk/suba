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
                MainView(router: app.router)
                    .environment(client)
                    .environment(app.router)
                    .onChange(of: client.isRemoved) { if client.isRemoved { Task { await app.unpair(.removed) } } }
                    .id(ObjectIdentifier(client))
            } else {
                PairScreen(app: app)
            }
        }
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
    @Bindable var router: Router
    @Environment(Client.self) private var client
    @State private var rows: [ConversationRow] = []

    var body: some View {
        NavigationSplitView {
            List(rows, selection: Binding { router.discussions.last?.id } set: { router.discussions = $0.map { [.init(id: $0)] } ?? [] }) { row in
                DiscussionRow(row: row).tag(row.id)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 400)
        } detail: {
            NavigationStack { if let chat = router.discussions.last { chat.screen } else { Palette.background } }
        }
        .task { do { for try await found in client.store.following(.personal) { rows = found } } catch {} }
        .task(id: client.isConnected) { if client.isConnected { await client.loadBackends() } }
    }
}
