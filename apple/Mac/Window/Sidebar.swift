import SubaCore
import SubaUI
import SwiftUI

/// Where to go: the tasks, the files, and the conversations, or what is found in them.
struct Sidebar: View {
    @Bindable var window: WindowState
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var rows: [ConversationRow]?
    /// Null: nothing is being looked for.
    @State private var found: [Found]?
    /// The server has answered too.
    @State private var isOver = false
    /// More than one line. The window shows what it showed.
    @State private var several: Set<Place> = []
    @FocusState private var isSearching: Bool
    @AppStorage(Preferences.automaticApart) private var automaticApart = true

    private var shown: ConversationFilter { window.filter == .all && automaticApart ? .personal : window.filter }

    var body: some View {
        List(selection: Binding(get: { several.isEmpty ? here : several }, set: choose)) {
            if let found { results(found) } else { everything }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: Place.self) { places in SelectionMenu(rows: rows(in: places), window: window) }
        .onDeleteCommand { window.deleted = rows(in: several.isEmpty ? here : several).filter { client.task(behind: $0) == nil }.map(\.conversation) }
        .searchable(text: $window.query, placement: .sidebar, prompt: "Rechercher partout")
        .searchFocused($isSearching)
        .onSubmit(of: .search) { if let first = found?.first { router.go(to: first.place) } }
        .onChange(of: window.wanted, initial: true) {
            guard window.wanted == .everywhere else { return }
            (isSearching, window.wanted) = (true, nil)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if needsEngine { connectEngine } }
        .toolbar {
            ToolbarItem {
                Button("Nouvelle discussion", systemImage: "square.and.pencil") { window.startConversation(client, router) }
                    .disabled(client.agents.isEmpty)
                    .help("Nouvelle discussion")
                    .popover(isPresented: $window.isChoosing, arrowEdge: .bottom) {
                        AgentPicker(agents: client.agents) { agent, isIncognito in
                            window.isChoosing = false
                            router.startConversation(with: agent, isIncognito: isIncognito, client)
                        }
                    }
            }
        }
        .task(id: shown) {
            rows = try? client.store.conversations(shown)
            do { for try await found in client.store.following(shown) { rows = found } } catch {}
        }
        .task(id: window.query) { await search(window.query) }
        .onChange(of: automaticApart) { if window.filter == .automatic { window.filter = .all } }
        .onChange(of: router.place) { several = [] }
        // One of them was archived or deleted.
        .onChange(of: rows?.map(\.id)) { if !several.isSubset(of: [.tasks(.upcoming), .tasks(.recurring), .files] + (rows ?? []).map(place)) { several = [] } }
    }

    // MARK: Where the user is

    private var here: Set<Place> {
        guard let place = router.place else { return [] }
        // Only a result is about a message.
        if found == nil, case .chat(var chat) = place {
            chat.message = nil
            return [.chat(chat)]
        }
        return [place]
    }

    private func choose(_ places: Set<Place>) {
        several = places.count > 1 ? places : []
        if places.count == 1, let place = places.first {
            if case .chat = place {
                window.isBrowsing = NSApp.currentEvent?.type == .keyDown
                // Its field takes the keyboard, but a frame later: until then the line would flash in the color of what has it.
                if !window.isBrowsing, !here.contains(place) { NSApp.windows.first { $0.identifier?.rawValue == SubaMacApp.window }?.makeFirstResponder(nil) }
            }
            router.go(to: place)
        }
    }

    private func rows(in places: Set<Place>) -> [ConversationRow] {
        (rows ?? []).filter { places.contains(place(of: $0)) }
    }

    private func place(of row: ConversationRow) -> Place {
        .chat(client.task(behind: row).map(Router.Chat.runs) ?? .init(id: row.id))
    }

    // MARK: The lines

    @ViewBuilder private var everything: some View {
        Section {
            Label { Text("À venir") } icon: { Icon.tasks.sized(17) }.badge(client.tasks.over.count).tag(Place.tasks(.upcoming))
            Label("Récurrent", systemImage: "repeat").tag(Place.tasks(.recurring))
            Label { Text("Fichiers") } icon: { Icon.files.sized(17) }.tag(Place.files)
        }
        Section {
            ForEach(rows ?? []) { row in SidebarRow(row: row).tag(place(of: row)).modifier(Swipes(row: row)) }
            if rows?.isEmpty == true {
                Text(window.filter == .all ? "Écris à un agent pour commencer." : "Rien ici pour l’instant.").foregroundStyle(.secondary).selectionDisabled()
            }
        } header: {
            FilterHeader(filter: $window.filter, automaticApart: automaticApart)
        }
    }

    // MARK: The search

    @ViewBuilder private func results(_ found: [Found]) -> some View {
        ForEach(found) { FoundRow(found: $0).tag($0.place) }
        if found.isEmpty, isOver {
            Text("Aucune discussion ne contient « \(window.query) ».").foregroundStyle(.secondary).selectionDisabled()
        }
    }

    /// First what is on this Mac, at once, then what only the server has.
    private func search(_ query: String) async {
        isOver = false
        guard !query.trimmed.isEmpty else { return found = nil }
        let here = (try? client.store.search(query)) ?? []
        found = here
        // Not at each letter.
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        let others = (try? await client.api.search(query)) ?? []
        guard !Task.isCancelled else { return }
        let known = Set(here.map(\.original))
        found = here + others.filter { !known.contains($0.original) }
        isOver = true
    }

    // MARK: No engine

    /// The first thing to do on a new server.
    private var needsEngine: Bool {
        !client.backends.isEmpty && !client.backends.contains(where: \.isReady) && !client.isOffline
    }

    private var connectEngine: some View {
        Button { router.open(.usage) } label: {
            Label { Text("Aucun moteur n’est connecté") } icon: { Image(systemName: "powerplug").foregroundStyle(Palette.danger) }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider() }
        .accessibilityHint("Ouvre les quotas")
    }
}

extension Found {
    fileprivate var place: Place { .chat(.init(id: conversation, message: message)) }
}

/// With two fingers, as on the iPhone.
private struct Swipes: ViewModifier {
    let row: ConversationRow
    @Environment(Client.self) private var client

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                if client.task(behind: row) == nil {
                    Button(row.conversation.pinned ? "Désépingler" : "Épingler", systemImage: row.conversation.pinned ? "pin.slash" : "pin") {
                        client.change([row.id], ConversationChanges(pinned: !row.conversation.pinned))
                    }
                    .tint(Palette.accent)
                }
            }
            .swipeActions(edge: .trailing) {
                Button(row.conversation.archived ? "Désarchiver" : "Archiver", systemImage: row.conversation.archived ? "tray.and.arrow.up" : "archivebox") {
                    client.change([row.id] + row.others, ConversationChanges(archived: !row.conversation.archived))
                }
                .tint(.gray)
            }
    }
}

/// By a right click, on one line or on all those that are selected.
private struct SelectionMenu: View {
    let rows: [ConversationRow]
    let window: WindowState
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router

    var body: some View {
        if rows.count == 1, client.task(behind: rows[0]) == nil {
            let conversation = rows[0].conversation
            ConversationMenu(conversation: conversation, isInList: false) { window.act($0, on: conversation, router) }
        } else if !rows.isEmpty {
            let isArchived = rows.allSatisfy(\.conversation.archived)
            // The line of a task stands for all its runs: they can only be put away together.
            if !rows.contains(where: { client.task(behind: $0) != nil }) {
                let conversations = rows.map(\.conversation), isPinned = conversations.allSatisfy(\.pinned)
                Button(isPinned ? "Désépingler" : "Épingler", systemImage: isPinned ? "pin.slash" : "pin") {
                    client.change(conversations.map(\.id), ConversationChanges(pinned: !isPinned))
                }
                if conversations.contains(where: { !$0.locked }) {
                    Button("Verrouiller", systemImage: "lock") {
                        client.change(conversations.map(\.id), ConversationChanges(locked: true))
                        for conversation in conversations where !conversation.locked { router.leave(conversation.id) }
                    }
                }
                archive(isArchived)
                Divider()
                Button("Supprimer \(conversations.count) discussions", systemImage: "trash", role: .destructive) { window.deleted = conversations }
            } else {
                archive(isArchived)
            }
        }
    }

    private func archive(_ isArchived: Bool) -> some View {
        Button(isArchived ? "Désarchiver" : "Archiver", systemImage: isArchived ? "tray.and.arrow.up" : "archivebox") {
            client.change(rows.flatMap { [$0.id] + $0.others }, ConversationChanges(archived: !isArchived))
        }
    }
}

/// What the list shows, and the menu that changes it.
private struct FilterHeader: View {
    @Binding var filter: ConversationFilter
    let automaticApart: Bool
    @Environment(Client.self) private var client
    /// The icon in the Dock counts them too, and they are not in « Tous ».
    @State private var hasUnreadApart = false

    var body: some View {
        HStack {
            title
            Spacer()
            Menu {
                Picker("Afficher", selection: $filter) {
                    Text("Tous").tag(ConversationFilter.all)
                    if client.agents.count > 1 { ForEach(client.agents) { Text(verbatim: $0.name).tag(ConversationFilter.agent($0.id)) } }
                    if automaticApart {
                        Label { Text("Automatiques") } icon: { if hasDot { Image(systemName: "circlebadge.fill") } }.tag(ConversationFilter.automatic)
                    }
                    Text("Archivées").tag(ConversationFilter.archived)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Image(systemName: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                    .overlay(alignment: .topTrailing) { if hasDot { Circle().fill(Palette.accent).frame(width: 6, height: 6).offset(x: 3, y: -2) } }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filtrer les discussions")
            .accessibilityLabel("Filtrer les discussions")
            .accessibilityValue(hasDot ? Text("Automatiques non lues") : title)
        }
        .padding(.trailing, 10)
        .task { do { for try await count in client.store.followingUnread(isAutomatic: true) { hasUnreadApart = count > 0 } } catch {} }
        .onChange(of: client.agents.map(\.id), initial: true) { if case .agent(let id) = filter, client.agent(id) == nil { filter = .all } }
    }

    private var hasDot: Bool { automaticApart && hasUnreadApart && filter != .automatic }

    private var title: Text {
        switch filter {
        case .agent(let id): Text(verbatim: client.agent(id)?.name ?? "")
        case .automatic: Text("Automatiques")
        case .archived: Text("Archivées")
        case .all, .personal, .runs: Text("Discussions")
        }
    }
}

/// « Parler à qui ? », with the mouse or with the arrows.
private struct AgentPicker: View {
    let agents: [Agent]
    /// The agent, and whether the conversation is private.
    let choose: (String, Bool) -> Void
    @State private var chosen: String?
    @FocusState private var isFocused: Bool

    init(agents: [Agent], choose: @escaping (String, Bool) -> Void) {
        (self.agents, self.choose) = (agents, choose)
        _chosen = State(initialValue: agents.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Parler à qui ?").font(.headline).padding(.horizontal, 8).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
            ForEach(agents.filter { !$0.isNeutral }, content: line)
            if agents.contains(where: \.isNeutral) {
                Text("Agents neutres").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
                ForEach(agents.filter(\.isNeutral)) { agent in
                    HStack(spacing: 0) {
                        line(agent)
                        // It begins at once: nothing could make it private afterwards.
                        Button { choose(agent.id, true) } label: {
                            Icon.ghost.sized(18).foregroundStyle(.secondary).frame(width: 32, height: 32).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Incognito")
                        .accessibilityLabel("Discussion privée avec \(agent.name)")
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 270)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.return) {
            chosen.map { choose($0, false) }
            return .handled
        }
    }

    private func line(_ agent: Agent) -> some View {
        Button { choose(agent.id, false) } label: {
            HStack(spacing: 10) {
                AvatarView(agent.avatar, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: agent.name)
                    if !agent.description.isEmpty { Text(verbatim: agent.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(chosen == agent.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { if $0 { chosen = agent.id } }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let index = (agents.firstIndex { $0.id == chosen } ?? 0) + step
        if agents.indices.contains(index) { chosen = agents[index].id }
        return .handled
    }
}
