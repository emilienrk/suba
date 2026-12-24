import SubaCore
import SubaUI
import SwiftUI

/// Everything about an agent. Nothing leaves before « Enregistrer », or « Créer » for a new one, whose `id` is null.
struct AgentPage: View {
    let id: String?
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    /// As the server has it.
    @State private var base: AgentDraft?
    @State private var draft: AgentDraft?
    @State private var backends = Remote<[Backend]>()
    @State private var secrets = Remote<[SecretName]>()
    @State private var voices = Remote<[ServerVoice]>()
    /// Null inside: the server is too old to list them.
    @State private var servers = Remote<[MCPServer]?>()
    @State private var skills = Remote<[Skill]?>()
    @State private var errand = Errand()
    @State private var sheet: Sheet?
    @State private var isLeaving = false
    @State private var deleted: Agent?
    @State private var server = ""

    private enum Sheet: String, Identifiable { case avatar, voice, login; var id: Self { self } }

    private static let mostInstructions = 4_000

    private var isChanged: Bool { draft != base }
    private var backend: Backend? { backends.value?.first { $0.name == draft?.backend } }
    private var backendName: String { backend?.label ?? Backend.name(draft?.backend ?? "") }

    var body: some View {
        Group {
            if let draft = Binding($draft) {
                form(draft)
            } else {
                ContentUnavailableView("Cet agent n’existe plus", systemImage: "person.crop.circle.badge.questionmark").background(Palette.background)
            }
        }
        .navigationTitle(id == nil ? "Nouvel agent" : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isChanged)
        .toolbar {
            if isChanged {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { isLeaving = true }
                        .confirmationDialog("Abandonner les changements ?", isPresented: $isLeaving, titleVisibility: .visible) {
                            Button("Abandonner", role: .destructive) { if id == nil { dismiss() } else { draft = base } }
                        }
                }
            }
            if id == nil || isChanged {
                ToolbarItem(placement: .confirmationAction) {
                    if errand.isRunning { ProgressView() } else {
                        Button(id == nil ? "Créer" : "Enregistrer", action: save).disabled(draft?.isComplete != true || !isChanged)
                    }
                }
            }
        }
        .onAppear { if draft == nil { start() } }
        .task(id: version) { await load() }
        .task(id: client.isConnected) { await backends.load(client.api.backends) }
        .task(id: client.isConnected) { await secrets.load(client.api.secrets) }
        .task(id: client.isConnected) { await servers.load(client.api.mcpServers) }
        .task(id: version) { await skills.load(client.api.skills) }  // the agent may have just made one
        .task(id: client.isConnected) {
            await voices.load(client.api.voices, saying: [
                .unavailable: String(localized: "Ton serveur ne sait pas lire à voix haute."),
                .unreachable: String(localized: "Les voix ne sont pas disponibles pour l’instant."),
                .notFound: String(localized: "Ton serveur est trop ancien pour choisir une voix."),
            ])
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .avatar: if let draft = Binding($draft) { AvatarSheet(draft: draft) }
            case .voice: if let draft = Binding($draft) { VoiceSheet(voice: draft.voice, voices: voices.value ?? []) }
            case .login:
                LoginSheet(backend: draft?.backend ?? "", accounts: backend?.accounts) {
                    Task {
                        await backends.load(client.api.backends)
                        await client.loadBackends(again: true)
                    }
                }
            }
        }
        .alert(errand)
    }

    private func form(_ draft: Binding<AgentDraft>) -> some View {
        SettingsForm {
            Section {
                VStack(spacing: 12) {
                    Button { sheet = .avatar } label: {
                        AvatarView(symbol: draft.wrappedValue.symbol, color: Color(hex: draft.wrappedValue.color) ?? Palette.accent, size: 84)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "pencil").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.text)
                                    .frame(width: 30, height: 30)
                                    .background(Palette.field, in: .circle)
                                    .overlay { Circle().stroke(Palette.background, lineWidth: 3) }
                            }
                    }
                    .accessibilityLabel("Changer l’avatar")
                    TextField("Nom", text: draft.name).font(.title.bold()).minimumScaleFactor(0.5).multilineTextAlignment(.center).accessibilityIdentifier("name")
                    TextField("À quoi il sert", text: draft.description, axis: .vertical)
                        .foregroundStyle(Palette.muted).multilineTextAlignment(.center).accessibilityIdentifier("description")
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
            Section {
                if let instructions = Binding(draft.instructions) {
                    TextField("Comment il parle, ce qu’il sait, ce qu’il ne fait jamais…", text: instructions, axis: .vertical)
                        .lineLimit(3...16)
                        .accessibilityIdentifier("instructions")
                } else {
                    Text(client.isOffline ? "Elles viendront avec la connexion." : "Un instant…").foregroundStyle(Palette.muted)
                }
            } header: {
                Text("Consignes")
            } footer: {
                if let count = draft.wrappedValue.instructions?.count, count > Self.mostInstructions {
                    Text("\(count) caractères : l’agent ne lit que les \(Self.mostInstructions) premiers.").foregroundStyle(Palette.danger)
                }
            }
            engine(draft)
            rights(draft)
            secretNames(draft)
            if skills.value != .some(nil) { skillNames(draft) }
            mcpServers(draft)
            if let agent = id.flatMap(client.agent) {
                Section {
                    Button("Supprimer cet agent", role: .destructive) { deleted = agent }
                        .foregroundStyle(Palette.danger)
                        .disabled(client.agents.count < 2)
                        .deletion(of: $deleted, errand) { dismiss() }
                } footer: {
                    if client.agents.count < 2 { Text("Il en faut au moins un.").foregroundStyle(Palette.muted) }
                }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Its engine

    @ViewBuilder private func engine(_ draft: Binding<AgentDraft>) -> some View {
        let installed = backends.value?.filter { $0.installed || $0.name == draft.wrappedValue.backend } ?? []
        Section {
            Picker("Moteur", selection: Binding { draft.wrappedValue.backend } set: { draft.wrappedValue.choose(backend: $0) }) {
                if installed.isEmpty { Text(backendName).tag(draft.wrappedValue.backend) }
                ForEach(installed) { Text($0.label).tag($0.name) }
            }
            Picker("Modèle", selection: draft.model) {
                Text("Par défaut").tag(String?.none)
                if let model = draft.wrappedValue.model, backend?.models.contains(where: { $0.id == model }) != true { Text(model).tag(String?(model)) }
                if let backend { ModelRows(engine: backend, chosen: draft.wrappedValue.model) }
            }
            Picker("Effort", selection: draft.effort) {
                Text("Par défaut").tag(String?.none)
                if let effort = draft.wrappedValue.effort, backend?.efforts.contains(effort) != true { Text(Backend.effortName(effort)).tag(String?(effort)) }
                ForEach(backend?.efforts ?? [], id: \.self) { Text(Backend.effortName($0)).tag(String?($0)) }
            }
            LabeledContent("Dossier") {
                TextField("Aucun", text: draft.folder).multilineTextAlignment(.trailing).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().keyboardType(.URL).accessibilityIdentifier("folder")
            }
            Button { sheet = .voice } label: {
                LabeledContent("Voix") {
                    HStack(spacing: 6) {
                        Text(voiceName(draft.wrappedValue.voice))
                        if voices.value != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true) }
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(voices.value == nil)
            if backend?.problem == .login { Button("Reconnecter \(backendName)") { sheet = .login } }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                switch backend?.problem {
                case .login: Text("\(backendName) est déconnecté : cet agent ne peut pas répondre.").foregroundStyle(Palette.danger)
                case .outdated: Text("\(backendName) est trop ancien : mets-le à jour sur le serveur.").foregroundStyle(Palette.danger)
                case .notInstalled: Text("\(backendName) n’est pas installé sur le serveur.").foregroundStyle(Palette.danger)
                default: EmptyView()
                }
                if let problem = backends.problem, backends.value == nil { Text(problem).foregroundStyle(Palette.muted) }
                Text("Le dossier est celui du serveur où il travaille, par exemple `~/projects/site`.").foregroundStyle(Palette.muted)
                if voices.value == nil, let problem = voices.problem, problem != backends.problem { Text(problem).foregroundStyle(Palette.muted) }
            }
        }
    }

    private func voiceName(_ id: String?) -> String {
        guard let id else { return String(localized: "Par défaut") }
        return voices.value?.first { $0.id == id }?.shortName ?? ServerVoice.shortName(of: id)
    }

    // MARK: What it may do

    private func rights(_ draft: Binding<AgentDraft>) -> some View {
        Section("Droits") {
            ForEach(draft.wrappedValue.visibleRights, id: \.self) { right in
                let canWithhold = backend?.canWithhold(right) ?? true
                Toggle(isOn: Binding { !canWithhold || draft.wrappedValue.rights.contains(right) } set: { isOn in
                    withAnimation { if isOn { draft.wrappedValue.rights.insert(right) } else { draft.wrappedValue.rights.remove(right) } }
                }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(right.name(splitsMemory: draft.wrappedValue.splitsMemory))
                        if !canWithhold {
                            Text("\(backendName) ne sait pas s’en passer.").font(.subheadline).foregroundStyle(Palette.muted)
                        } else if let detail = right.detail {
                            Text(detail).font(.subheadline).foregroundStyle(Palette.muted)
                        }
                    }
                }
                .disabled(!canWithhold)
                .accessibilityIdentifier(right.rawValue)
            }
        }
    }

    private func secretNames(_ draft: Binding<AgentDraft>) -> some View {
        Section {
            // Those of the agent first come from the agent itself: they are there without a network.
            let names = Set(secrets.value?.map(\.name) ?? []).union(draft.wrappedValue.secrets).sorted()
            if names.isEmpty { Text(secrets.value == nil ? "Un instant…" : "Aucun secret sur le serveur").foregroundStyle(Palette.muted) }
            ForEach(names, id: \.self) { name in
                Toggle(isOn: draft.secrets.contains(name)) { Text(name).font(.callout.monospaced()) }
            }
        } header: {
            Text("Secrets")
        } footer: {
            Text("L’agent peut se servir de leur valeur. Pour en ajouter : Réglages, Secrets.").foregroundStyle(Palette.muted)
        }
    }

    private func skillNames(_ draft: Binding<AgentDraft>) -> some View {
        let listed = skills.value ?? nil, canRead = draft.wrappedValue.rights.contains(.terminal)
        return Section {
            // One that was deleted has no effect, and could not be sent back.
            choice(
                "all-skills", draft.skills, from: base?.skills, among: listed?.map(\.name), keepingOthers: listed == nil,
                lines: typeSize.isAccessibilitySize ? 3 : 1
            ) { name in listed?.first { $0.name == name }?.description }
            .disabled(!canRead)
        } header: {
            Text("Skills")
        } footer: {
            if !canRead { Text("Il lui faut « Terminal et fichiers ».").foregroundStyle(Palette.muted) }
        }
    }

    private func mcpServers(_ draft: Binding<AgentDraft>) -> some View {
        let listed = servers.value ?? nil, isOld = servers.value == .some(nil)
        return Section {
            if let suba = Binding(draft.suba) {
                Toggle(isOn: suba) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Suba").font(.callout.monospaced())
                        Text("Range tes discussions et règle l’app à ta place. Il te demande avant ce qui compte.").font(.subheadline).foregroundStyle(Palette.muted)
                    }
                }
                .accessibilityIdentifier("suba")
            }
            // One that was chosen stays there, to be taken off, even when the server does not have it any more.
            choice("all-servers", all: draft.wrappedValue.suba == nil ? "Tous" : "Tous les autres", draft.mcpServers, from: base?.mcpServers, among: listed?.map(\.name), keepingOthers: true, saysNone: !isOld) {
                remark(on: $0, among: listed)
            }
            if isOld, let chosen = Binding(draft.mcpServers) {
                HStack {
                    TextField("Ajouter par son nom", text: $server).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { add(to: chosen) }
                    Button("Ajouter", systemImage: "plus.circle.fill") { add(to: chosen) }
                        .labelStyle(.iconOnly).disabled(server.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } header: {
            Text("Serveurs MCP")
        } footer: {
            Text(draft.wrappedValue.suba == nil ? "Ils se déclarent sur le serveur, dans `config.yaml`." : "Demande à un agent qui a Suba d’en ajouter un, ou déclare-le dans `config.yaml`.")
                .foregroundStyle(Palette.muted)
        }
    }

    /// Null: all of them, and those to come. Otherwise, one switch for each. `listed` is null as long as the server has not said them.
    @ViewBuilder private func choice(
        _ id: String, all: LocalizedStringKey = "Tous", _ chosen: Binding<Set<String>?>, from former: Set<String>?, among listed: [String]?, keepingOthers: Bool,
        lines: Int? = nil, saysNone: Bool = true, remark: @escaping (String) -> String?
    ) -> some View {
        Toggle(all, isOn: Binding { chosen.wrappedValue == nil } set: { chosen.wrappedValue = $0 ? nil : former ?? Set(listed ?? []) })
            .accessibilityIdentifier(id)
        if let ticked = Binding(chosen) {
            let others = keepingOthers ? ticked.wrappedValue.union(former ?? []) : []
            let names = others.union(listed ?? []).sorted()
            ForEach(names, id: \.self) { name in
                Toggle(isOn: ticked.contains(name)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.callout.monospaced())
                        if let remark = remark(name), !remark.isEmpty {
                            Text(remark).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(lines)
                        }
                    }
                }
                .accessibilityIdentifier(name)
            }
            if names.isEmpty, saysNone { Text(listed == nil ? "Un instant…" : "Aucun sur ton serveur").foregroundStyle(Palette.muted) }
        }
    }

    private func remark(on name: String, among listed: [MCPServer]?) -> String? {
        guard let listed else { return nil }
        guard let server = listed.first(where: { $0.name == name }) else { return String(localized: "Il n’est plus sur ton serveur.") }
        guard !server.works(with: draft?.backend ?? "") else { return nil }
        return String(localized: "Pas avec \(backendName).")
    }

    private func add(to chosen: Binding<Set<String>>) {
        let name = server.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { chosen.wrappedValue.insert(name) }
        server = ""
    }

    // MARK: The server

    private struct Version: Equatable { var rev: Int?; var isConnected: Bool }
    private var version: Version { Version(rev: id.flatMap(client.agent)?.rev, isConnected: client.isConnected) }

    private func start() {
        if let id {
            base = client.agent(id).map(AgentDraft.init)
        } else {
            let first = client.agents.first
            base = AgentDraft(backend: first?.backend ?? "claude", splitsMemory: first?.memoryWrite != nil, suba: first?.suba.map { _ in false })
        }
        draft = base
    }

    /// The instructions only come from here. What the user is changing stays.
    private func load() async {
        guard let id, client.agent(id) != nil, let agent = try? await client.api.agent(id) else { return }
        let fresh = AgentDraft(agent)
        if !isChanged {
            (base, draft) = (fresh, fresh)
        } else if base?.instructions == nil {
            base?.instructions = fresh.instructions
            draft?.instructions = fresh.instructions
        }
    }

    private func save() {
        guard let draft else { return }
        let changes = draft.changes(from: id == nil ? nil : base, listed: skills.value ?? nil)
        errand.run([.invalid: refusal(draft), .notFound: String(localized: "Cet agent n’existe plus.")]) {
            if let id {
                let saved = AgentDraft(try await client.api.changeAgent(id, changes))
                (base, self.draft) = (saved, saved)
            } else {
                _ = try await client.api.addAgent(changes)
                dismiss()
            }
        }
    }

    /// The server says it in English: what it can refuse here is a folder, a skill or a name of `config.yaml`.
    private func refusal(_ draft: AgentDraft) -> String {
        var causes: [String] = []
        if draft.folder != base?.folder, !draft.folder.isEmpty { causes.append(String(localized: "le dossier « \(draft.folder) » existe sur le serveur")) }
        if let servers = draft.mcpServers, servers != base?.mcpServers, !servers.isEmpty {
            causes.append(String(localized: "les serveurs MCP choisis sont dans `config.yaml`"))
        }
        if let skills = draft.skills, skills != base?.skills, !skills.isEmpty { causes.append(String(localized: "les skills choisis existent encore")) }
        guard !causes.isEmpty else { return String(localized: "Le serveur a refusé ces réglages.") }
        return String(localized: "Le serveur a refusé ces réglages. Vérifie que \(causes.formatted(.list(type: .and))).")
    }
}

extension Right {
    fileprivate func name(splitsMemory: Bool) -> LocalizedStringKey {
        switch self {
        case .terminal: "Terminal et fichiers"
        case .web: "Web"
        case .memory: splitsMemory ? "Lire la mémoire générale" : "Accès à ma mémoire"
        case .memoryWrite: "Y écrire"
        case .ownMemory: "Sa propre mémoire"
        case .phone: "Mon iPhone"
        case .autonomous: "Agir sans me demander"
        }
    }

    fileprivate var detail: LocalizedStringKey? {
        switch self {
        case .phone: "Rappels, calendrier, position"
        case .autonomous: "Même pour ce qui ne se défait pas"
        default: nil
        }
    }
}

extension Binding where Value == Set<String> {
    fileprivate func contains(_ name: String) -> Binding<Bool> {
        Binding<Bool> { wrappedValue.contains(name) } set: { if $0 { wrappedValue.insert(name) } else { wrappedValue.remove(name) } }
    }
}

extension View {
    /// Asks before an agent goes, and says what becomes of what it had.
    func deletion(of agent: Binding<Agent?>, _ errand: Errand, done: @escaping () -> Void = {}) -> some View {
        modifier(AgentDeletion(agent: agent, errand: errand, done: done))
    }
}

private struct AgentDeletion: ViewModifier {
    @Binding var agent: Agent?
    let errand: Errand
    let done: () -> Void
    @Environment(Client.self) private var client

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Supprimer \(agent?.name ?? "") ?", isPresented: Binding { agent != nil } set: { if !$0 { agent = nil } }, titleVisibility: .visible, presenting: agent
        ) { agent in
            Button("Supprimer", role: .destructive) {
                errand.run([.conflict: String(localized: "\(agent.name) travaille en ce moment. Arrête-le d’abord.")]) {
                    try await client.api.deleteAgent(agent.id)
                    done()
                }
            }
        } message: { agent in
            if let heir = client.agents.first(where: { $0.id != agent.id }) {
                Text("Ses consignes sont effacées. Ses discussions et ses tâches passent à \(heir.name).")
            }
        }
    }
}
