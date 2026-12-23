import SubaCore
import SubaUI
import SwiftUI

/// Above the field: « Opus · Moyen », who answers the next message, and with what.
struct EngineMenu: View {
    let model: ChatModel

    private var client: Client { model.client }
    private var choice: Conversation.Choice { model.choice }
    private var engine: Backend? { client.backends.first { $0.name == model.backend } }

    var body: some View {
        Menu {
            EnginePickers(model: model, isInMenu: true)
        } label: {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(Palette.muted)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .contentShape(.rect.inset(by: -6))
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Moteur, modèle et effort")
        .accessibilityValue(title)
        .accessibilityIdentifier("engine")
    }

    private var title: String {
        let effort = (choice.effort ?? model.agent?.effort).map(Backend.effortName)
        return [modelName ?? engine?.label ?? Backend.name(model.backend), effort].compactMap(\.self).joined(separator: " · ")
    }

    /// Null for the one that the CLI takes by itself.
    private var modelName: String? {
        guard let id = choice.model ?? model.agentModel, id != "default" else { return nil }
        return engine?.models.first { $0.id == id }?.label ?? id
    }
}

/// The model, the effort and the engine: in the menu, or in « Détails ».
struct EnginePickers: View {
    let model: ChatModel
    var isInMenu = false

    private var client: Client { model.client }
    private var choice: Conversation.Choice { model.choice }
    private var isAgents: Bool { choice.backend == nil && choice.model == nil && choice.effort == nil }

    var body: some View {
        if let engine = client.backends.first(where: { $0.name == model.backend }) {
            if isInMenu {
                Section("Modèle") { models(engine).pickerStyle(.inline) }
                efforts(engine).pickerStyle(.menu)
                engines.pickerStyle(.menu)
            } else {
                engines
                models(engine)
                efforts(engine)
            }
            if !isAgents {
                Button("Comme l’agent", systemImage: "arrow.uturn.backward") {
                    model.change(ConversationChanges(backend: .some(nil), model: .some(nil), effort: .some(nil)))
                }
            }
        } else {
            Text(client.isOffline ? "Les choix se lisent avec une connexion." : "Un instant…")
        }
    }

    private func models(_ engine: Backend) -> some View {
        Picker("Modèle", selection: Binding { choice.model ?? model.agentModel } set: { model.change(ConversationChanges(model: .some($0))) }) {
            // Over the model of the agent, only `default` can say it.
            if model.agentModel == nil {
                Text("Par défaut").tag(String?.none)
            } else if engine.models.contains(where: { $0.id == "default" }) {
                Text("Par défaut").tag(String?("default"))
            }
            if let id = choice.model ?? model.agentModel, !engine.models.contains(where: { $0.id == id }) { Text(id).tag(String?(id)) }
            ForEach(engine.models.filter { $0.id != "default" }) { Text($0.label).tag(String?($0.id)) }
        }
    }

    private func efforts(_ engine: Backend) -> some View {
        Picker("Effort", selection: Binding { choice.effort ?? model.agent?.effort } set: { model.change(ConversationChanges(effort: .some($0))) }) {
            if model.agent?.effort == nil { Text("Par défaut").tag(String?.none) }
            ForEach(engine.efforts, id: \.self) { Text(Backend.effortName($0)).tag(String?($0)) }
        }
    }

    private var engines: some View {
        Picker("Moteur", selection: Binding { model.backend } set: { model.change(ConversationChanges(backend: .some($0))) }) {
            ForEach(client.backends.filter { $0.isReady || $0.name == model.backend }) { Text($0.label).tag($0.name) }
        }
    }
}
