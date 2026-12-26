import SubaCore
import SubaUI
import SwiftUI

/// Beside a conversation: what there is to know of it, or what it says of some words.
struct ChatPanel: View {
    @Bindable var model: ChatModel

    var body: some View {
        if model.isSearching { SearchPanel(model: model) } else { DetailsPanel(model: model) }
    }
}

private struct DetailsPanel: View {
    let model: ChatModel
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var usage = Remote<Usage>()

    var body: some View {
        Form {
            Section {
                if let agent = model.agent {
                    Button { router.open(.agent(agent.id)) } label: {
                        HStack(spacing: 10) {
                            AvatarView(agent.avatar, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(agent.name).fontWeight(.semibold)
                                if !agent.description.isEmpty { Text(agent.description).font(.subheadline).foregroundStyle(Palette.muted) }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Régler cet agent")
                    .accessibilityIdentifier("details-agent")
                }
                if let context = model.conversation?.context { ContextRow(context: context) }
            }
            Section {
                EnginePickers(model: model)
                if !model.isIncognito, !model.isSubAgent { HandOverMenu(agent: model.choice.agent) { model.change(ConversationChanges(agent: $0)) } }
            }
            if let windows, !windows.isEmpty { Section("Quotas") { ForEach(windows, id: \.label) { WindowRow(window: $0) } } }
            if model.isIncognito {
                Section {
                    LabeledContent("Droits", value: String(localized: "Lecture seule"))
                    Button("Garder cette discussion") { model.keep() }.disabled(!model.canKeep).accessibilityIdentifier("keep")
                }
            }
        }
        .formStyle(.grouped)
        .task(id: client.isConnected) {
            await usage.load(client.api.usage)
            await usage.refresh(client.api)
        }
    }

    /// Of its engine only.
    private var windows: [Usage.Window]? { usage.value?.backends.first { $0.name == model.backend }?.windows }
}

/// What is on the Mac at once, then further back as the older messages come.
private struct SearchPanel: View {
    let model: ChatModel
    @State private var query = ""
    @State private var found: [Found] = []
    @State private var end = End.none
    @FocusState private var isTyping: Bool

    private enum End { case none, beginning, noNetwork }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Rechercher dans la discussion", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isTyping)
                .accessibilityLabel("Rechercher dans la discussion")
                .onExitCommand { model.isSearching = false }
                .padding(12)
            List {
                ForEach(found) { result in
                    Button { if let message = result.message { Task { await model.reveal(message) } } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.at.short).font(.subheadline).foregroundStyle(Palette.muted)
                            Text(verbatim: result.extract.plain).lineLimit(3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("result")
                }
                if let note { Text(note).foregroundStyle(Palette.muted).padding(.vertical, 12) }
            }
            .scrollContentBackground(.hidden)
        }
        .onAppear { isTyping = true }
        .onChange(of: WindowState.shared.wanted, initial: true) { if WindowState.shared.wanted == .conversation { (isTyping, WindowState.shared.wanted) = (true, nil) } }
        .task(id: query) { await search() }
    }

    private var note: LocalizedStringKey? {
        switch end {
        case .none: nil
        case .beginning: found.isEmpty ? "Aucun message ne contient « \(query) »." : nil
        case .noNetwork: "Les messages plus anciens ne sont pas sur \(ThisDevice.this), et le serveur est injoignable."
        }
    }

    private func search() async {
        end = .none
        look()
        // Not at each letter.
        guard !query.trimmed.isEmpty, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
        do {
            while try await model.client.sync.loadOlder(model.id) { look() }
            end = .beginning
        } catch {
            if !Task.isCancelled { end = .noNetwork }
        }
    }

    private func look() {
        found = (try? model.client.store.search(query, in: model.id, limit: 200)) ?? []
    }
}
