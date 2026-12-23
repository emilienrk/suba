import SubaCore
import SubaUI
import SwiftUI

/// The avatar at the top of a conversation. Around it, how full the context is.
struct DetailsButton: View {
    let model: ChatModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var share: Double? { model.conversation?.context?.share }

    var body: some View {
        Button {
            UIApplication.shared.closeKeyboard()
            model.isDetailed = true
        } label: {
            Group { if model.isIncognito, !model.isNew { IncognitoAvatar() } else { AvatarView(model.agent?.avatar, size: 36) } }
                .frame(width: 44, height: 44)
                .overlay { if let share { ContextRing(share: share).animation(reduceMotion ? nil : .smooth, value: share) } }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Détails")
        .accessibilityValue(share.map { Text("Contexte rempli à \($0.formatted(.percent.precision(.fractionLength(0))))") } ?? Text(""))
        .accessibilityIdentifier("details")
    }
}

private struct ContextRing: View {
    let share: Double

    private var color: Color { share >= 0.95 ? .red : share >= 0.8 ? .orange : Palette.link }

    var body: some View {
        ZStack {
            Circle().stroke(Palette.line, lineWidth: 2.5)
            Circle().trim(from: 0, to: share).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .padding(1.25)
    }
}

/// What there is to know about a conversation, and to do with it.
struct DetailsSheet: View {
    let model: ChatModel
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var usage = Remote<Usage>()
    @State private var renamed: Conversation?
    @State private var deleted: [Conversation] = []

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    if let agent = model.agent { link(to: agent) }
                    if let context = model.conversation?.context { ContextRow(context: context) }
                }
                Section { EnginePickers(model: model) }
                if let windows, !windows.isEmpty { Section("Quotas") { ForEach(windows, id: \.label) { WindowRow(window: $0) } } }
                actions
            }
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle("Détails")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() }.tint(Palette.text) } }
            .renaming($renamed)
            .deleting($deleted) { leave() }
            .alert(model.errand)
            .onChange(of: model.conversation?.archived) { if $1 == true { leave() } }
        }
        .presentationDetents([.medium, .large])
        .task(id: client.isConnected) {
            await usage.load(client.api.usage)
            await usage.refresh(client.api)
        }
    }

    /// Of its engine only.
    private var windows: [Usage.Window]? { usage.value?.backends.first { $0.name == model.backend }?.windows }

    private func link(to agent: Agent) -> some View {
        NavigationLink { AgentPage(id: agent.id) } label: {
            HStack(spacing: 12) {
                AvatarView(agent.avatar)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.name).font(.headline)
                    if !agent.description.isEmpty { Text(agent.description).font(.subheadline).foregroundStyle(Palette.muted) }
                }
            }
        }
        .accessibilityIdentifier("details-agent")
    }

    @ViewBuilder private var actions: some View {
        if model.isIncognito {
            Section {
                LabeledContent("Droits", value: String(localized: "Lecture seule"))
                Button("Garder cette discussion", systemImage: "tray.and.arrow.down") { model.keep() }
                    .disabled(!model.canKeep)
                    .accessibilityIdentifier("keep")
            }
        } else {
            Section {
                HandOverMenu(agent: model.choice.agent) { model.change(ConversationChanges(agent: $0)) }
                if let conversation = model.conversation {
                    ConversationMenu(conversation: conversation, isInList: false) { action in
                        switch action {
                        case .rename(let conversation): renamed = conversation
                        case .delete(let conversations): deleted = conversations
                        case .select: break
                        }
                    }
                }
            }
        }
    }

    private func leave() {
        dismiss()
        if router.discussions.last?.id == model.id { router.discussions = [] }
    }
}

private struct ContextRow: View {
    let context: Conversation.Context

    var body: some View {
        LabeledContent {
            if let share = context.share { Text(share, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
        } label: {
            Text("Contexte")
            Text(words).foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("context")
    }

    private var words: LocalizedStringKey {
        let tokens = context.tokens.formatted()
        guard let limit = context.limit?.formatted() else { return context.estimated ? "environ \(tokens) jetons" : "\(tokens) jetons" }
        return context.estimated ? "environ \(tokens) sur \(limit)" : "\(tokens) sur \(limit)"
    }
}
