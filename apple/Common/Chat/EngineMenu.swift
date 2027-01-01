import SubaCore
import SubaUI
import SwiftUI

/// Above the field: « Sonnet 5.6 », who answers the next message.
struct EngineMenu: View {
    let model: ChatModel
    @State private var isSearching = false

    var body: some View {
        Menu {
            EnginePickers(model: model) { isSearching = true }
        } label: {
            HStack(spacing: 5) {
                if let source = model.answering?.source {
                    // Both always show: two models may have the same name.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) { names(Text(verbatim: "· \(source.title)")) }
                        VStack(alignment: .leading, spacing: 0) { names(Text(source.title)) }.padding(.vertical, 5)
                    }
                } else {
                    Text(model.modelName).lineLimit(1)
                }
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
        .accessibilityValue(model.answering?.fullName ?? model.modelName)
        .accessibilityIdentifier("engine")
        .searchingModels(of: model, $isSearching)
    }

    @ViewBuilder private func names(_ source: Text) -> some View {
        Text(model.modelName).lineLimit(1)
        source.fontWeight(.regular).foregroundStyle(Palette.muted).lineLimit(1)
    }
}

extension View {
    /// What the menu of a long list opens: nothing in a menu can show it.
    func searchingModels(of model: ChatModel, _ isSearching: Binding<Bool>) -> some View {
        sheet(isPresented: isSearching) { if let engine = model.engine { ModelSheet(choice: model.modelChoice(of: engine)) } }
    }
}

extension ChatModel {
    var engine: Backend? { client.backends.first { $0.name == backend } }

    func modelChoice(of engine: Backend) -> ModelChoice {
        let id = choice.model ?? agentModel
        // Over the model of the agent, only `default` can say it.
        let usual: String?? = agentModel == nil ? .some(nil) : engine.models.contains { $0.id == "default" } ? "default" : .none
        return ModelChoice(engine: engine, selection: Binding { id } set: { self.change(ConversationChanges(model: .some($0))) }, chosen: id.map(engine.model),
                           choices: client.modelChoices, usual: usual)
    }
}

/// The model, the effort and the engine: in the menu, or in « Détails ».
struct EnginePickers: View {
    let model: ChatModel
    /// In a menu: opens all the models, when there are too many for it.
    var onSearch: (() -> Void)?

    private var client: Client { model.client }
    private var choice: Conversation.Choice { model.choice }
    private var isAgents: Bool { choice.backend == nil && choice.model == nil && choice.effort == nil }

    var body: some View {
        if let engine = model.engine {
            let choice = model.modelChoice(of: engine)
            if let onSearch {
                ModelMenu(choice: choice, onSearch: onSearch)
                efforts(engine).pickerStyle(.menu)
                engines.pickerStyle(.menu)
            } else {
                engines
                ModelPicker(choice: choice)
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
