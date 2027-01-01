import SubaCore
import SubaUI
import SwiftUI

/// The settings, in a window of their own.
struct SettingsWindow: View {
    let app: AppModel

    var body: some View {
        Group {
            if let client = app.client {
                SettingsView(router: app.router).environment(client).environment(app.router).environment(app).id(ObjectIdentifier(client))
            } else {
                ContentUnavailableView("Ce Mac n’est relié à aucun serveur", systemImage: "server.rack")
            }
        }
        .windowResizeBehavior(.enabled)
        .background(WindowStyle())
        .frame(minWidth: 720, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
    }
}

/// What the scene does not give to its window: a bar of one line, and a focus that is not on the name of the agent.
private struct WindowStyle: NSViewRepresentable {
    final class Anchor: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            window?.toolbarStyle = .unified
            window?.initialFirstResponder = self
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

/// What is being changed on the page of each agent: another page does not lose it.
@MainActor
private final class AgentEdits {
    private var edits: [SettingsPage: AgentEdit] = [:]

    subscript(page: SettingsPage) -> AgentEdit {
        if let edit = edits[page] { return edit }
        let edit = AgentEdit()
        edits[page] = edit
        return edit
    }

    /// The new one has a page of its own, and the next one starts from nothing.
    func made(_ agent: Agent?) {
        edits[.newAgent] = nil
        if let agent { edits[.agent(agent.id)] = AgentEdit(agent) }
    }
}

/// `router.settings` says what is open: a page of the sidebar, then those that it leads to.
private struct SettingsView: View {
    @Bindable var router: Router
    @Environment(Client.self) private var client
    /// Where the user has just dropped them, until the server says the same.
    @State private var order: [String]?
    @State private var deleted: Agent?
    @State private var errand = Errand()
    @State private var edits = AgentEdits()

    private var agents: [Agent] {
        guard let order else { return client.agents }
        return client.agents.sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
    }

    /// Never empty: the window shows the first agent when nothing was asked for.
    private var section: SettingsPage { router.settings.first?.section ?? agents.first.map { .agent($0.id) } ?? .application }

    /// What is open in a page of the sidebar. Its stack empties itself when it goes away: that is not for the one that takes its place.
    private func path(of page: SettingsPage) -> Binding<[SettingsPage]> {
        Binding { router.settings.first == page ? Array(router.settings.dropFirst()) : router.settings } set: { if page == section { router.settings = [page] + $0 } }
    }

    var body: some View {
        NavigationSplitView {
            sidebar.toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 280)
        } detail: {
            NavigationStack(path: path(of: section)) { page(section).navigationDestination(for: SettingsPage.self, destination: page) }.id(section)
        }
        .progressViewStyle(SmallProgressStyle())  // for the bar
        .toolbar { ToolbarSpacer(.fixed) }  // the bar keeps its height on a page that has no button
        .alert(errand)
        .onChange(of: client.agents.map(\.id)) { former, now in
            order = nil
            // The page that is open stays there when another agent becomes the first.
            if router.settings.isEmpty, let first = former.first { router.settings = [.agent(first)] }
            if case .agent(let id) = section, former.contains(id), !now.contains(id) { router.settings = [] }
        }
    }

    private var sidebar: some View {
        List(selection: Binding { section } set: { if let page = $0, page != section { router.settings = [page] } }) {
            Section("Agents") {
                lines(usual)
                line("Nouvel agent", "plus", .newAgent)
            }
            if !neutral.isEmpty { Section("Agents neutres") { lines(neutral) } }
            Section("Ce Mac") {
                line("Application", "macbook", .application)
                line("Modèles", "cpu", .models)
            }
            Section("Serveur") {
                line("Quotas", "gauge.with.needle", .usage)
                line("Secrets", "key", .secrets)
                line("Outils", "wrench.and.screwdriver", .tools)
                line("Mémoire", "brain", .memory)
                line("Rangement", "archivebox", .tidying)
                line("Appareils", "macbook.and.iphone", .devices)
                line("Serveur", "server.rack", .server)
            }
        }
    }

    private func line(_ name: LocalizedStringKey, _ symbol: String, _ page: SettingsPage) -> some View { Label(name, systemImage: symbol).tag(page) }

    private var usual: [Agent] { agents.filter { !$0.isNeutral } }
    private var neutral: [Agent] { agents.filter(\.isNeutral) }

    private func lines(_ group: [Agent]) -> some View {
        ForEach(group) { agent in
            Label { Text(agent.name) } icon: { AvatarView(agent.avatar, size: 20) }
                .badge(edits[.agent(agent.id)].isChanged ? Text("Modifié") : nil)
                .tag(SettingsPage.agent(agent.id))
                .contextMenu { Button("Supprimer…", systemImage: "trash", role: .destructive) { deleted = agent }.disabled(client.isLastUsual(agent)) }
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

    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .agent(let id): AgentPage(id: id, edit: edits[page]) { _ in router.settings = [] }
        case .newAgent:
            AgentPage(id: nil, edit: edits[page]) { made in
                edits.made(made)
                router.settings = made.map { [.agent($0.id)] } ?? []
            }
        case .application, .notifications, .permissions: ApplicationPage()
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

extension SettingsPage {
    /// The page of the sidebar that leads to it.
    fileprivate var section: SettingsPage {
        switch self {
        case .modelsOf: .models
        case .secret: .secrets
        case .tool: .tools
        case .memoryHistory: .memory
        case .usageHistory, .providers: .usage
        case .notifications, .permissions: .application
        default: self
        }
    }
}
