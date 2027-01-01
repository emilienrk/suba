import SubaCore
import SubaUI
import SwiftUI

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
                    lines(usual)
                    line("Nouvel agent", "plus", .newAgent)
                } header: {
                    Text("Agents")
                } footer: {
                    if usual.count > 1 { Text("Le premier répond quand tu n’en choisis pas.").foregroundStyle(Palette.muted) }
                }
                if !neutral.isEmpty { Section("Agents neutres") { lines(neutral) } }
                Section("Cet iPhone") {
                    line("Application", "iphone", .application)
                    line("Modèles", "cpu", .models)
                    line("Notifications", "bell", .notifications)
                    line("Autorisations", "hand.raised", .permissions)
                }
                Section("Serveur") {
                    line("Quotas", "gauge.with.needle", .usage)
                    line("Secrets", "key", .secrets)
                    line("Outils", "wrench.and.screwdriver", .tools)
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

    private var usual: [Agent] { agents.filter { !$0.isNeutral } }
    private var neutral: [Agent] { agents.filter(\.isNeutral) }

    private func lines(_ group: [Agent]) -> some View {
        ForEach(group) { agent in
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
                if !client.isLastUsual(agent) { Button("Supprimer", systemImage: "trash") { deleted = agent }.tint(.red) }
            }
            .deletion(of: Binding { deleted?.id == agent.id ? deleted : nil } set: { deleted = $0 }, errand)
        }
        .onMove { move(group, $0, $1) }
    }

    private func move(_ group: [Agent], _ from: IndexSet, _ to: Int) {
        var ids = group.map(\.id)
        guard let moved = from.first.map({ ids[$0] }) else { return }
        ids.move(fromOffsets: from, toOffset: to)
        let all = group.first?.isNeutral == true ? usual.map(\.id) + ids : ids + neutral.map(\.id)
        guard let place = all.firstIndex(of: moved), ids != group.map(\.id) else { return }
        order = all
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
        case .usageHistory: UsageHistoryPage()
        case .providers(let engine): ProvidersPage(backend: engine)
        case .secrets: SecretsPage()
        case .secret(let name, let kind): SecretPage(name: name, kind: kind)
        case .models: ModelsPage()
        case .modelsOf(let engine): EngineModelsPage(name: engine)
        case .tools: ToolsPage()
        case .tool(let tool): ToolPage(tool: tool)
        case .memory: MemoryPage()
        case .memoryHistory: MemoryHistoryPage()
        case .tidying: TidyingPage()
        case .devices: DevicesPage()
        case .server: ServerPage()
        }
    }
}
