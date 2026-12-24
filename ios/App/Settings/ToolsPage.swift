import SubaCore
import SubaUI
import SwiftUI

/// What the agents may be given, besides their rights.
enum Tool: Hashable {
    /// Suba itself, which is on every server.
    case suba
    case skill(Skill), server(MCPServer)

    var name: String {
        switch self {
        case .suba: "Suba"
        case .skill(let skill): skill.name
        case .server(let server): server.name
        }
    }

    func isUsed(by agent: Agent) -> Bool {
        switch self {
        case .suba: agent.suba == true
        case .skill(let skill): agent.uses(skill)
        case .server(let server): agent.uses(server)
        }
    }
}

/// The skills and the MCP servers, with who uses them. They are made elsewhere.
struct ToolsPage: View {
    /// Null: the server is too old to list them.
    private struct Listed { var skills: [Skill]?, servers: [MCPServer]? }

    @Environment(Client.self) private var client
    @State private var listed = Remote<Listed>()

    var body: some View {
        SettingsForm {
            RemoteRow(remote: listed, retry: load)
            if let listed = listed.value {
                if let skills = listed.skills {
                    section("Skills", skills.map(Tool.skill), hasNone: skills.isEmpty, none: "Demande à un agent d’en créer un, ou dépose-le dans `workspace/skills`.")
                }
                if let servers = listed.servers {
                    section("Serveurs MCP", (hasSuba ? [.suba] : []) + servers.map(Tool.server), hasNone: servers.isEmpty,
                            none: hasSuba ? "Demande à un agent qui a Suba d’en ajouter un, ou déclare-le dans `config.yaml`." : "Ils se déclarent sur le serveur, dans `config.yaml`.")
                }
                if listed.skills == nil, listed.servers == nil { Text("Ton serveur est trop ancien pour les lister.").foregroundStyle(Palette.muted) }
            }
        }
        .navigationTitle("Outils")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
    }

    /// An older server does not know this right.
    private var hasSuba: Bool { client.agents.first?.suba != nil }

    private func section(_ title: LocalizedStringKey, _ tools: [Tool], hasNone: Bool, none: LocalizedStringKey) -> some View {
        Section(title) {
            ForEach(tools, id: \.self) { tool in
                NavigationLink(value: SettingsPage.tool(tool)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tool.name).font(.callout.monospaced())
                        if tool == .suba { Text("Range tes discussions et règle l’app à ta place.").font(.subheadline) }
                        Text(users(tool)).font(.subheadline).foregroundStyle(Palette.muted)
                    }
                }
            }
            if hasNone { Text(none).foregroundStyle(Palette.muted) }
        }
    }

    private func load() async {
        await listed.load {
            async let skills = client.api.skills(), servers = client.api.mcpServers()
            return try await Listed(skills: skills, servers: servers)
        }
    }

    /// And its engines, for an MCP server.
    private func users(_ tool: Tool) -> String {
        let users = client.agents.filter(tool.isUsed)
        let names = users.isEmpty ? String(localized: "Aucun agent")
            : users.count == client.agents.count && users.count > 1 ? String(localized: "Tous les agents") : users.map(\.name).formatted(.list(type: .and))
        guard case .server(let server) = tool else { return names }
        return "\(names) · \(server.backends?.map(Backend.name).formatted(.list(type: .and)) ?? String(localized: "Tous les moteurs"))"
    }
}

/// One of them, and the agents that have it.
struct ToolPage: View {
    let tool: Tool
    @Environment(Client.self) private var client
    /// The agents that had all of them when this page took one off: they get them all back, those to come included.
    @State private var hadAll: Set<String> = []

    var body: some View {
        SettingsForm {
            if case .skill(let skill) = tool, !skill.description.isEmpty { Section { Text(skill.description) } }
            if tool == .suba {
                Section {
                    Text("Un agent peut ranger tes discussions et tes fichiers, créer d’autres agents ou changer les réglages.")
                } footer: {
                    Text("Pour ce qui compte, il te demande chaque fois. Il ne voit ni tes discussions verrouillées, ni la valeur de tes secrets.")
                        .foregroundStyle(Palette.muted)
                }
            }
            Section("Agents qui s’en servent") {
                ForEach(client.agents) { agent in
                    let obstacle = obstacle(for: agent)
                    ServerToggle(isOn: tool.isUsed(by: agent)) { try await give(to: agent, $0) } label: {
                        HStack(spacing: 12) {
                            AvatarView(agent.avatar, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.name)
                                if let obstacle { Text(obstacle).font(.subheadline).foregroundStyle(Palette.muted) }
                            }
                        }
                    }
                    .disabled(obstacle != nil)
                }
            }
        }
        .navigationTitle(tool.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Why this agent cannot use it, whatever its list says.
    private func obstacle(for agent: Agent) -> String? {
        switch tool {
        case .suba: nil
        case .skill: agent.terminal ? nil : String(localized: "Il lui faut « Terminal et fichiers ».")
        case .server(let server): server.works(with: agent.backend) ? nil : String(localized: "Pas avec \(Backend.name(agent.backend)).")
        }
    }

    private func give(to agent: Agent, _ isOn: Bool) async throws {
        var changes = AgentChanges()
        switch tool {
        case .suba: changes.suba = isOn
        case .skill: changes.skills = .some(names(agent, agent.skills, isOn, try await client.api.skills()?.map(\.name)))
        case .server: changes.mcpServers = .some(names(agent, agent.mcpServers, isOn, try await client.api.mcpServers()?.map(\.name)))
        }
        do { try await client.api.changeAgent(agent.id, changes) } catch let error as APIError where error.code == .invalid {
            throw Gone(name: tool.name)
        }
    }

    /// Null when that is all of them again, for an agent that had them all.
    private func names(_ agent: Agent, _ former: [String]?, _ isOn: Bool, _ listed: [String]?) -> [String]? {
        let names = AgentChanges.names(former, tool.name, isOn: isOn, listed: listed ?? [])
        if former == nil { hadAll.insert(agent.id) }
        return isOn && hadAll.contains(agent.id) && Set(names) == Set(listed ?? []) ? nil : names
    }

    private struct Gone: LocalizedError {
        let name: String
        var errorDescription: String? { String(localized: "\(name) n’est plus sur le serveur.") }
    }
}
