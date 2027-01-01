import SubaCore
import SubaUI
import SwiftUI

/// A model to choose, among those of an engine.
@MainActor
struct ModelChoice {
    let engine: Backend?
    let selection: Binding<String?>
    let chosen: Backend.Model?
    let choices: ModelChoices
    /// What « Par défaut » selects. Null: it is not offered.
    var usual: String?? = .some(nil)

    /// Beyond that, a menu is no way to find one.
    private static let mostInMenu = 30

    var pinned: [Backend.Model] { engine.map(choices.pinned) ?? [] }
    var groups: [ModelChoices.Group] { engine.map { choices.groups(of: $0, chosen: chosen?.id) } ?? [] }
    var isLong: Bool { groups.reduce(0) { $0 + $1.models.count } > Self.mostInMenu }
    var isUsual: Bool { chosen == nil || chosen?.id == "default" }
    /// It was chosen, and the engine does not give it any more, or is still to answer.
    var isMissing: Bool { !isUsual && engine?.models.contains { $0.id == chosen?.id } != true }

    /// The one that is chosen, when nothing else in the menu has it.
    var apart: Backend.Model? { isMissing || (isLong && !isUsual && !pinned.contains { $0.id == chosen?.id }) ? chosen : nil }
    /// All of them, for an engine that has one provider.
    var untitled: ModelChoices.Group? { isLong ? nil : groups.first { $0.source == nil } }
}

/// In a menu. A long list only has the models that the user pinned: the others are in a `ModelSheet`.
struct ModelMenu: View {
    let choice: ModelChoice
    let onSearch: () -> Void

    var body: some View {
        Section {
            if let usual = choice.usual { row(usual, isOn: choice.isUsual) { Text("Par défaut") } }
            if let chosen = choice.apart { row(chosen, saysSource: true) }
            ForEach(choice.pinned) { row($0, saysSource: true) }
            if let all = choice.untitled {
                if !choice.pinned.isEmpty { Divider() }
                ForEach(all.models) { row($0, saysSource: false) }
            }
        }
        if choice.isLong {
            Button("Tous les modèles…", systemImage: "magnifyingglass", action: onSearch)
        } else {
            // Not an inline picker: it would hide the title of its section.
            ForEach(choice.groups) { group in
                if let source = group.source { Section(source.title) { ForEach(group.models) { row($0, saysSource: false) } } }
            }
        }
    }

    private func row(_ model: Backend.Model, saysSource: Bool) -> some View {
        row(model.id, isOn: model.id == choice.chosen?.id) {
            Text(model.label)
            if saysSource, let source = model.source { Text(source.title) }  // a menu puts the second text under the first one
        }
    }

    private func row(_ id: String?, isOn: Bool, @ViewBuilder name: () -> some View) -> some View {
        Toggle(isOn: Binding { isOn } set: { _ in choice.selection.wrappedValue = id }, label: name)
            .toggleStyle(.automatic)  // the switches of a form cannot be touched in a menu
    }
}

/// The row of a form.
struct ModelPicker: View {
    let choice: ModelChoice
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isSearching = false

    var body: some View {
        Menu {
            ModelMenu(choice: choice) { isSearching = true }
        } label: {
            // Not a `LabeledContent`, which a form of a Mac takes apart: nothing would open the menu.
            let isTall = typeSize.isAccessibilitySize
            (isTall ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())) {
                Text("Modèle").foregroundStyle(Palette.text).fixedSize()
                VStack(alignment: isTall ? .leading : .trailing, spacing: 2) {
                    if let chosen = choice.chosen, !choice.isUsual {
                        Text(chosen.label)
                        if let source = chosen.source { Text(source.title).font(.subheadline).foregroundStyle(Palette.muted) }
                    } else {
                        Text("Par défaut")
                    }
                }
                .multilineTextAlignment(isTall ? .leading : .trailing)
                .pickerValue()
                .frame(maxWidth: .infinity, alignment: isTall ? .leading : .trailing)
            }
            .contentShape(.rect)
        }
        .menuOrder(.fixed)
        .menuStyle(.button)
        .menuIndicator(.hidden)  // that of a Mac, beside ours
        .buttonStyle(.plain)
        .accessibilityLabel("Modèle")
        .accessibilityValue(choice.isUsual ? String(localized: "Par défaut") : choice.chosen?.fullName ?? "")
        .accessibilityIdentifier("model")
        .sheet(isPresented: $isSearching) { ModelSheet(choice: choice) }
    }
}

/// All the models of an engine that has many.
struct ModelSheet: View {
    let choice: ModelChoice
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            let pinned = choice.pinned.filter { $0.matches(search) }
            let groups = choice.groups.compactMap { group in
                let found = group.models.filter { $0.matches(search) }
                return found.isEmpty ? nil : (source: group.source, models: found)
            }
            SettingsForm {
                if search.isEmpty, let usual = choice.usual { Section { line(Text("Par défaut"), usual, isOn: choice.isUsual) } }
                if search.isEmpty, choice.isMissing, let chosen = choice.chosen { Section { line(chosen, saysSource: true) } }
                if !pinned.isEmpty { Section("Épinglés") { ForEach(pinned) { line($0, saysSource: true) } } }
                ForEach(groups, id: \.source) { group in
                    Section(group.source?.title ?? "") { ForEach(group.models) { line($0, saysSource: false) } }
                }
            }
            .overlay { if !search.isEmpty, pinned.isEmpty, groups.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, placement: .underTitle, prompt: "Chercher un modèle")
            .typing(.name)
            .navigationTitle("Modèle")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer", systemImage: "xmark") { dismiss() } } }
        }
        .frame(idealHeight: 560)
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))  // a list has no size of its own on a Mac
    }

    private func line(_ model: Backend.Model, saysSource: Bool) -> some View {
        line(ModelLine(model: model, saysSource: saysSource), model.id, isOn: choice.chosen?.id == model.id)
    }

    private func line(_ name: some View, _ id: String?, isOn: Bool) -> some View {
        Button {
            choice.selection.wrappedValue = id
            dismiss()
        } label: {
            HStack {
                name
                Spacer()
                if isOn { Image(systemName: "checkmark").foregroundStyle(Palette.link).accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// On a page: where it comes from is under its name, unless its section says it.
struct ModelLine: View {
    let model: Backend.Model
    let saysSource: Bool
    var effort: String?

    var body: some View {
        let more = [saysSource ? model.source?.title : nil, effort].compactMap(\.self)
        VStack(alignment: .leading, spacing: 2) {
            Text(model.label).multilineTextAlignment(.leading)
            if !more.isEmpty { Text(more.joined(separator: " · ")).font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.leading) }
        }
    }
}

extension Backend.Model {
    func matches(_ search: String) -> Bool {
        search.isEmpty || fullName.localizedStandardContains(search) || id.localizedStandardContains(search)
    }
}
