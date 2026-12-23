import SubaCore
import SubaUI
import SwiftUI

/// A page of the settings. Each one has its file in this folder.
enum SettingsPage: Hashable {
    case agent(String), newAgent
    case application, notifications, permissions, usage, secrets, memory, tidying, devices, server
    case secret(String)
    case microphoneProbe, dictationProbe, notificationProbe

    /// `suba://settings/<name>`.
    init?(link: String) {
        let pages: [String: SettingsPage] = [
            "application": .application, "notifications": .notifications, "permissions": .permissions, "usage": .usage, "secrets": .secrets,
            "memory": .memory, "tidying": .tidying, "devices": .devices, "server": .server,
        ]
        guard let page = pages[link] else { return nil }
        self = page
    }
}

struct SettingsScreen: View {
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    /// Where the user has just dropped them, until the server says the same.
    @State private var order: [String]?
    @State private var deleted: Agent?
    @State private var errand = Errand()
    @State private var editMode = EditMode.inactive

    private var agents: [Agent] {
        guard let order else { return client.agents }
        return client.agents.sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
    }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.settings) {
            SettingsForm {
                Section {
                    ForEach(agents) { agent in
                        NavigationLink(value: SettingsPage.agent(agent.id)) {
                            HStack(spacing: 12) {
                                AvatarView(agent.avatar, size: 38)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(agent.name)
                                    Text(Backend.name(agent.backend)).font(.subheadline).foregroundStyle(Palette.muted)
                                }
                            }
                        }
                        .swipeActions {
                            // Neither `onDelete` nor a destructive role: the list would take the row away before the answer, and crash.
                            if agents.count > 1 { Button("Supprimer", systemImage: "trash") { deleted = agent }.tint(.red) }
                        }
                        .deletion(of: Binding { deleted?.id == agent.id ? deleted : nil } set: { deleted = $0 }, errand)
                    }
                    .onMove(perform: move)
                    line("Nouvel agent", "plus", .newAgent)
                } header: {
                    Text("Agents")
                } footer: {
                    if agents.count > 1 { Text("Le premier répond quand tu n’en choisis pas.").foregroundStyle(Palette.muted) }
                }
                Section("Cet iPhone") {
                    line("Application", "iphone", .application)
                    line("Notifications", "bell", .notifications)
                    line("Autorisations", "hand.raised", .permissions)
                }
                Section("Serveur") {
                    line("Quotas", "gauge.with.needle", .usage)
                    line("Secrets", "key", .secrets)
                    line("Mémoire", "brain", .memory)
                    line("Rangement", "archivebox", .tidying)
                    line("Appareils", "iphone.gen3.radiowaves.left.and.right", .devices)
                    line("Serveur", "server.rack", .server)
                }
            }
            .navigationTitle("Réglages")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar { if agents.count > 1 { EditButton() } }
            .environment(\.editMode, $editMode)
            .onChange(of: client.agents.map(\.id)) { order = nil }
            .alert(errand)
            .navigationDestination(for: SettingsPage.self, destination: page)
        }
    }

    private func move(_ from: IndexSet, _ to: Int) {
        var ids = agents.map(\.id)
        guard let moved = from.first.map({ ids[$0] }) else { return }
        ids.move(fromOffsets: from, toOffset: to)
        guard let place = ids.firstIndex(of: moved), ids != agents.map(\.id) else { return }
        order = ids
        errand.run {
            var changes = AgentChanges()
            changes.position = place
            do { try await client.api.changeAgent(moved, changes) } catch { order = nil; throw error }
        }
    }

    private func line(_ name: LocalizedStringKey, _ symbol: String, _ page: SettingsPage) -> some View {
        NavigationLink(value: page) { Label(name, systemImage: symbol).foregroundStyle(Palette.text) }
    }

    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .agent(let id): AgentPage(id: id)
        case .newAgent: AgentPage(id: nil)
        case .application: ApplicationPage()
        case .notifications: NotificationsPage()
        case .permissions: PermissionsPage()
        case .usage: UsagePage()
        case .secrets: SecretsPage()
        case .secret(let name): SecretPage(name: name)
        case .memory: MemoryPage()
        case .tidying: TidyingPage()
        case .devices: DevicesPage()
        case .server: ServerPage()
        case .microphoneProbe: MicrophoneProbeScreen()
        case .dictationProbe: DictationProbeScreen()
        case .notificationProbe: NotificationProbeScreen()
        }
    }
}

/// A page of settings, with the cards of the mockup.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(Client.self) private var client

    var body: some View {
        Form { Group { content }.listRowBackground(Palette.card) }
            .foregroundStyle(Palette.text, Palette.muted)  // the grey of iOS is too light on white: 3.4 to 1
            .scrollContentBackground(.hidden)
            .background { Palette.background.ignoresSafeArea() }  // behind the keyboard too
            .switches()
            .offlineBanner(client)
    }
}

extension View {
    /// The green of the mockup: the blue of the buttons is too close to white in the dark theme.
    func switches() -> some View { toggleStyle(SwitchToggleStyle(tint: Color(hex: "#1f8a4c") ?? Palette.accent)) }
}

/// A page that is still to come.
struct EmptyPage: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text("Bientôt."))
            .background(Palette.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}
