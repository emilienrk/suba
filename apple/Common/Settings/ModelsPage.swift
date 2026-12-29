import SubaCore
import SubaUI
import SwiftUI

/// The engines whose models can be pinned or hidden.
struct ModelsPage: View {
    @Environment(Client.self) private var client

    var body: some View {
        SettingsForm {
            ForEach(client.backends.filter(\.isReady)) { engine in
                NavigationLink(value: SettingsPage.modelsOf(engine.name)) {
                    let hidden = client.modelChoices.hidden(of: engine).count
                    HStack {
                        Text(engine.label).frame(maxWidth: .infinity, alignment: .leading)
                        if hidden > 0 { Text(hidden == 1 ? "1 caché" : "\(hidden) cachés").foregroundStyle(Palette.muted) }
                    }
                }
            }
            if client.backends.isEmpty {
                Text(client.isOffline ? "Les choix se lisent avec une connexion." : "Un instant…").foregroundStyle(Palette.muted)
            }
        }
        .navigationTitle("Modèles")
        .inlineTitle()
    }
}

/// The pinned ones come first where a model is chosen, and the hidden ones are only here.
struct EngineModelsPage: View {
    let name: String

    @Environment(Client.self) private var client
    @State private var search = ""
    @State private var errand = Errand()

    private var choices: ModelChoices { client.modelChoices }

    var body: some View {
        SettingsForm {
            if let engine = client.backends.first(where: { $0.name == name }) {
                if client.keepsEfforts, search.isEmpty {
                    Picker("Effort", selection: effort(of: engine)) { EffortRows(engine: engine, chosen: choices.effort(of: engine)) }
                }
                section("Épinglés", choices.pinned(of: engine), engine)
                section("Affichés", choices.others(of: engine), engine)
                section("Cachés", choices.hidden(of: engine), engine)
            }
        }
        .searchable(text: $search, placement: .underTitle, prompt: "Chercher un modèle")
        .typing(.name)
        .navigationTitle(Backend.name(name))
        .inlineTitle()
        .toolbar {
            if let engine = client.backends.first(where: { $0.name == name }) {
                Menu("Plus", systemImage: "ellipsis") {
                    Button("Cacher les non épinglés", systemImage: "eye.slash") { change { $0.hideOthers(of: engine) } }
                        .disabled(choices.others(of: engine).isEmpty)
                    Button("Tout afficher", systemImage: "eye") { change { $0.showAll(of: engine) } }
                        .disabled(choices.hidden(of: engine).isEmpty)
                }
            }
        }
        .alert(errand)
    }

    private func change(_ edit: (inout ModelChoices) -> Void) {
        var next = choices
        edit(&next)
        withAnimation { client.change(next) { errand.problem = $0.words() } }
    }

    /// Without a model, that of the whole engine.
    private func effort(_ model: String? = nil, of engine: Backend) -> Binding<String?> {
        Binding { choices.effort(model, of: engine) } set: { effort in change { $0.setEffort(effort, for: model, of: engine) } }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ models: [Backend.Model], _ engine: Backend) -> some View {
        let found = models.filter { search.isEmpty || $0.label.localizedStandardContains(search) || $0.id.localizedStandardContains(search) }
        if !found.isEmpty { Section(title) { ForEach(found) { row($0, engine) } } }
    }

    private func row(_ model: Backend.Model, _ engine: Backend) -> some View {
        let isPinned = choices.pinned(of: engine).contains(model), isHidden = choices.hidden(of: engine).contains(model)
        return HStack(spacing: 4) {
            name(model, engine).foregroundStyle(isHidden ? Palette.muted : Palette.text).frame(maxWidth: .infinity, alignment: .leading)
            button(isPinned ? "Ne plus épingler" : "Épingler", isPinned ? "pin.fill" : "pin", isOn: isPinned, model) { $0.pin(model.id, of: engine, !isPinned) }
            button(isHidden ? "Afficher" : "Cacher", isHidden ? "eye.slash" : "eye", isOn: false, model) { $0.hide(model.id, of: engine, !isHidden) }
        }
        .buttonStyle(.borderless)  // each one answers for itself, not the whole row
    }

    /// Its name opens the choice of its effort, which shows once there is one.
    @ViewBuilder private func name(_ model: Backend.Model, _ engine: Backend) -> some View {
        if client.keepsEfforts {
            let effort = choices.effort(model.id, of: engine)
            Menu {
                Picker("Effort", selection: self.effort(model.id, of: engine)) { EffortRows(engine: engine, chosen: effort) }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.label).multilineTextAlignment(.leading)
                        if let effort { Text(Backend.effortName(effort)).font(.subheadline).foregroundStyle(Palette.muted) }
                    }
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).font(.footnote).foregroundStyle(Palette.muted)
                }
                .frame(minHeight: 36)
                .contentShape(.rect)
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel("Effort de \(model.label)")
            .accessibilityValue(effort.map(Backend.effortName) ?? String(localized: "Par défaut"))
        } else {
            Text(model.label)
        }
    }

    private func button(_ name: LocalizedStringKey, _ symbol: String, isOn: Bool, _ model: Backend.Model, edit: @escaping (inout ModelChoices) -> Void) -> some View {
        Button { change(edit) } label: {
            Image(systemName: symbol).foregroundStyle(isOn ? Palette.accent : Palette.muted).frame(width: 40, height: 36).contentShape(.rect)
        }
        .accessibilityLabel(Text("\(Text(name)) \(model.label)"))
    }
}

private struct EffortRows: View {
    let engine: Backend
    let chosen: String?

    var body: some View {
        Text("Par défaut").tag(String?.none)
        if let chosen, !engine.efforts.contains(chosen) { Text(Backend.effortName(chosen)).tag(String?(chosen)) }
        ForEach(engine.efforts, id: \.self) { Text(Backend.effortName($0)).tag(String?($0)) }
    }
}

/// The rows of a picker of models: the pinned ones, then the others.
struct ModelRows: View {
    let engine: Backend
    let chosen: String?

    let choices: ModelChoices

    var body: some View {
        let pinned = choices.pinned(of: engine), others = choices.others(of: engine, chosen: chosen)
        ForEach(pinned) { Text($0.label).tag(String?($0.id)) }
        if !pinned.isEmpty, !others.isEmpty { Divider() }
        ForEach(others) { Text($0.label).tag(String?($0.id)) }
    }
}
