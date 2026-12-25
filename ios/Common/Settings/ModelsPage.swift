import SubaCore
import SubaUI
import SwiftUI

/// The engines whose models can be pinned or hidden.
struct ModelsPage: View {
    @Environment(Client.self) private var client
    @AppStorage(Preferences.models) private var choices = ModelChoices()

    var body: some View {
        SettingsForm {
            ForEach(client.backends.filter(\.isReady)) { engine in
                NavigationLink(value: SettingsPage.modelsOf(engine.name)) {
                    let hidden = choices.hidden(of: engine).count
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
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The pinned ones come first where a model is chosen, and the hidden ones are only here.
struct EngineModelsPage: View {
    let name: String

    @Environment(Client.self) private var client
    @AppStorage(Preferences.models) private var choices = ModelChoices()
    @State private var search = ""

    var body: some View {
        SettingsForm {
            if let engine = client.backends.first(where: { $0.name == name }) {
                section("Épinglés", choices.pinned(of: engine), engine)
                section("Affichés", choices.others(of: engine), engine)
                section("Cachés", choices.hidden(of: engine), engine)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Chercher un modèle")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle(Backend.name(name))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let engine = client.backends.first(where: { $0.name == name }) {
                Menu("Plus", systemImage: "ellipsis") {
                    Button("Cacher les non épinglés", systemImage: "eye.slash") { withAnimation { choices.hideOthers(of: engine) } }
                        .disabled(choices.others(of: engine).isEmpty)
                    Button("Tout afficher", systemImage: "eye") { withAnimation { choices.showAll(of: engine) } }
                        .disabled(choices.hidden(of: engine).isEmpty)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ models: [Backend.Model], _ engine: Backend) -> some View {
        let found = models.filter { search.isEmpty || $0.label.localizedStandardContains(search) || $0.id.localizedStandardContains(search) }
        if !found.isEmpty { Section(title) { ForEach(found) { row($0, engine) } } }
    }

    private func row(_ model: Backend.Model, _ engine: Backend) -> some View {
        let isPinned = choices.pinned(of: engine).contains(model), isHidden = choices.hidden(of: engine).contains(model)
        return HStack(spacing: 4) {
            Text(model.label).foregroundStyle(isHidden ? Palette.muted : Palette.text).frame(maxWidth: .infinity, alignment: .leading)
            button(isPinned ? "Ne plus épingler" : "Épingler", isPinned ? "pin.fill" : "pin", isOn: isPinned, model) { choices.pin(model.id, of: engine, !isPinned) }
            button(isHidden ? "Afficher" : "Cacher", isHidden ? "eye.slash" : "eye", isOn: false, model) { choices.hide(model.id, of: engine, !isHidden) }
        }
        .buttonStyle(.borderless)  // each one answers for itself, not the whole row
    }

    private func button(_ name: LocalizedStringKey, _ symbol: String, isOn: Bool, _ model: Backend.Model, action: @escaping () -> Void) -> some View {
        Button { withAnimation { action() } } label: {
            Image(systemName: symbol).foregroundStyle(isOn ? Palette.accent : Palette.muted).frame(width: 40, height: 36).contentShape(.rect)
        }
        .accessibilityLabel(Text("\(Text(name)) \(model.label)"))
    }
}

/// The rows of a picker of models: the pinned ones, then the others.
struct ModelRows: View {
    let engine: Backend
    let chosen: String?

    @AppStorage(Preferences.models) private var choices = ModelChoices()

    var body: some View {
        let pinned = choices.pinned(of: engine), others = choices.others(of: engine, chosen: chosen)
        ForEach(pinned) { Text($0.label).tag(String?($0.id)) }
        if !pinned.isEmpty, !others.isEmpty { Divider() }
        ForEach(others) { Text($0.label).tag(String?($0.id)) }
    }
}
