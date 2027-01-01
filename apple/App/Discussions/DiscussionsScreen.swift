import SubaCore
import SubaUI
import SwiftUI

struct DiscussionsScreen: View {
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var filter = ConversationFilter.all
    @State private var rows: [ConversationRow]?
    @State private var query = ""
    @State private var isChoosing = false
    @State private var renamed: Conversation?
    @State private var deleted: [Conversation] = []
    /// Null: nothing is being selected.
    @State private var selected: Set<String>?
    @AppStorage(Preferences.automaticApart) private var automaticApart = true

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.discussions) {
            Group {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    list
                } else {
                    SearchResults(query: query)
                }
            }
            .background { Palette.background.ignoresSafeArea() }  // behind the keyboard too
            .offlineBanner(client)
            .navigationTitle("Discussions")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                if selected == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Nouvelle discussion", systemImage: "square.and.pencil") { start() }.disabled(client.agents.isEmpty)
                    }
                } else {
                    ToolbarItemGroup(placement: .bottomBar) { selectionBar }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Rechercher partout")
            .renaming($renamed)
            .deleting($deleted) { selected = nil }
            .navigationDestination(for: Router.Chat.self) { $0.screen }
        }
        .tabs(isHidden: selected != nil || router.discussions.last?.isTask == false)
        .sheet(isPresented: $isChoosing) { AgentSheet { router.startConversation(with: $0, isIncognito: $1, client) } }
        .asksForLostVoice()
    }

    private var list: some View {
        List(selection: Binding { selected ?? [] } set: { if selected != nil { selected = $0 } }) {
            FilterBar(filter: $filter, automaticApart: automaticApart)
                .selectionDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            ForEach(rows ?? []) { row in if let task = client.task(behind: row) { TaskLine(row: row, task: task) } else { line(row) } }
            if rows?.isEmpty == true { empty.listRowSeparator(.hidden).listRowBackground(Color.clear).selectionDisabled() }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(selected == nil ? .inactive : .active))
        .animation(.easeOut(duration: 0.2), value: selected == nil)
        .task(id: shown) {
            rows = try? client.store.conversations(shown)
            do { for try await found in client.store.following(shown) { rows = found } } catch {}
        }
        .onChange(of: automaticApart) { if filter == .automatic { filter = .all } }
    }

    private var shown: ConversationFilter { filter == .all && automaticApart ? .personal : filter }

    private func line(_ row: ConversationRow) -> some View {
        Button {
            guard selected != nil else { return router.discussions = [.init(id: row.id)] }
            selected?.formSymmetricDifference([row.id])
        } label: {
            DiscussionRow(row: row)
        }
        .buttonStyle(.plain)
        .modifier(LineMenu(row: row, isOff: selected != nil, act: act))
        .swipeActions(edge: .leading) {
            Button(row.conversation.pinned ? "Désépingler" : "Épingler", systemImage: row.conversation.pinned ? "pin.slash" : "pin") {
                client.change([row.id], ConversationChanges(pinned: !row.conversation.pinned))
            }
            .tint(Palette.accent)
        }
        .swipeActions(edge: .trailing) {
            Button(row.conversation.archived ? "Désarchiver" : "Archiver", systemImage: row.conversation.archived ? "tray.and.arrow.up" : "archivebox") {
                client.change([row.id], ConversationChanges(archived: !row.conversation.archived))
            }
            .tint(.gray)
        }
        .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("discussion")
    }

    private func act(_ action: ConversationAction) {
        switch action {
        case .rename(let conversation): renamed = conversation
        case .delete(let conversations): deleted = conversations
        case .select(let conversation): selected = [conversation.id]
        case .putAway: break
        }
    }

    /// Those that are selected and still in the list.
    private var chosen: [Conversation] { (rows ?? []).map(\.conversation).filter { selected?.contains($0.id) == true } }

    @ViewBuilder private var selectionBar: some View {
        Button("Annuler") { selected = nil }
        Spacer()
        Button(filter == .archived ? "Désarchiver" : "Archiver") {
            client.change(chosen.map(\.id), ConversationChanges(archived: filter != .archived))
            selected = nil
        }
        .disabled(chosen.isEmpty)
        Spacer()
        Button(chosen.isEmpty ? "Supprimer" : "Supprimer \(chosen.count)") { deleted = chosen }
            .tint(Palette.danger)
            .disabled(chosen.isEmpty)
    }

    private var empty: some View {
        Text(filter == .all ? "Rien ici pour l’instant. Écris à un agent pour commencer." : "Rien ici pour l’instant.")
            .foregroundStyle(Palette.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 30)
    }

    private func start() {
        if client.agents.count > 1 {
            isChoosing = true
        } else if let agent = client.agents.first {
            router.newConversation(with: agent.id)
        }
    }
}

/// Above the menu, a peek at the conversation. Not at a locked one.
private struct LineMenu: ViewModifier {
    let row: ConversationRow
    let isOff: Bool
    let act: (ConversationAction) -> Void
    @Environment(Client.self) private var client

    func body(content: Content) -> some View {
        if isOff {
            content
        } else if row.conversation.locked {
            content.contextMenu { ConversationMenu(conversation: row.conversation, act: act) }
        } else {
            content.contextMenu { ConversationMenu(conversation: row.conversation, act: act) } preview: { ConversationPeek(row: row).environment(client) }
        }
    }
}

/// « Tous », each agent, « Automatiques », « Archivées ».
private struct FilterBar: View {
    @Binding var filter: ConversationFilter
    let automaticApart: Bool
    @Environment(Client.self) private var client
    /// The tab counts them too, and they are not in « Tous ».
    @State private var hasUnreadApart = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(.all, Text("Tous"))
                if client.agents.count > 1 { ForEach(client.agents) { chip(.agent($0.id), Text($0.name)) } }
                if automaticApart { chip(.automatic, Text("Automatiques"), hasDot: hasUnreadApart) }
                chip(.archived, Text("Archivées"))
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .task { do { for try await count in client.store.followingUnread(isAutomatic: true) { hasUnreadApart = count > 0 } } catch {} }
    }

    private func chip(_ value: ConversationFilter, _ name: Text, hasDot: Bool = false) -> some View {
        let isOn = filter == value
        return Button { filter = value } label: {
            name
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isOn ? Palette.background : Palette.text)
                .padding(.horizontal, 15)
                .frame(minHeight: 44)
                .background(isOn ? Palette.text : Palette.card, in: .capsule)
                .overlay(alignment: .topTrailing) { if hasDot { Circle().fill(Palette.accent).frame(width: 11, height: 11) } }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityValue(hasDot ? Text("Non lues") : Text(""))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// « Parler à qui ? »
private struct AgentSheet: View {
    /// The agent, and whether the conversation is private.
    let onChoice: (String, Bool) -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 300

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("Parler à qui ?").font(.title2.bold()).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                ForEach(client.usualAgents, content: line)
                if !client.neutralAgents.isEmpty {
                    Text("Agents neutres").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.muted)
                        .padding(.top, 12).accessibilityAddTraits(.isHeader)
                    ForEach(client.neutralAgents) { agent in
                        HStack(spacing: 0) {
                            line(agent)
                            // It begins at once: nothing could make it private afterwards.
                            Button { choose(agent, isIncognito: true) } label: {
                                Icon.ghost.sized(24).foregroundStyle(Palette.muted).frame(width: Touch.size, height: 60).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Discussion privée avec \(agent.name)")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
    }

    private func choose(_ agent: Agent, isIncognito: Bool = false) {
        dismiss()
        onChoice(agent.id, isIncognito)
    }

    private func line(_ agent: Agent) -> some View {
        Button { choose(agent) } label: {
            HStack(spacing: 14) {
                AvatarView(agent.avatar)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.name).font(.headline)
                    if !agent.description.isEmpty { Text(agent.description).font(.subheadline).foregroundStyle(Palette.muted) }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 60)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
