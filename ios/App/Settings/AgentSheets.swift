import SubaCore
import SubaUI
import SwiftUI

/// A symbol and a color.
struct AvatarSheet: View {
    @Binding var draft: AgentDraft
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var cell = 48

    private static let symbols: [(id: String, name: LocalizedStringKey)] = [
        ("sparkle", "Étincelle"), ("star", "Étoile"), ("heart", "Cœur"), ("bolt", "Éclair"), ("flame", "Flamme"), ("leaf", "Feuille"),
        ("globe", "Globe"), ("book", "Livre"), ("newspaper", "Journal"), ("graduationcap", "Études"), ("briefcase", "Mallette"),
        ("hammer", "Marteau"), ("terminal", "Terminal"), ("chevron.left.forwardslash.chevron.right", "Code"), ("server.rack", "Serveur"),
        ("cpu", "Processeur"), ("waveform.path.ecg", "Pouls"), ("dumbbell", "Haltère"), ("figure.run", "Course à pied"),
        ("stethoscope", "Stéthoscope"), ("fork.knife", "Couverts"), ("cart", "Courses"), ("creditcard", "Carte bancaire"),
        ("chart.bar", "Histogramme"), ("chart.line.uptrend.xyaxis", "Courbe"), ("calendar", "Calendrier"), ("checklist", "Liste à cocher"),
        ("envelope", "Enveloppe"), ("music.note", "Musique"), ("film", "Film"), ("camera", "Appareil photo"), ("photo", "Photo"),
        ("paintbrush", "Pinceau"), ("pencil", "Crayon"), ("lightbulb", "Ampoule"), ("brain", "Cerveau"), ("house", "Maison"),
        ("car", "Voiture"), ("airplane", "Avion"), ("map", "Carte"), ("pawprint", "Patte"), ("gamecontroller", "Manette"), ("moon", "Lune"),
        ("sun.max", "Soleil"), ("cloud", "Nuage"), ("shield", "Bouclier"), ("key", "Clé"), ("person", "Personne"),
    ]
    private static let colors: [(hex: String, name: LocalizedStringKey)] = [
        ("#2563c9", "Bleu"), ("#0f766e", "Turquoise"), ("#15803d", "Vert"), ("#4d7c0f", "Olive"), ("#a16207", "Ocre"), ("#a8480f", "Orange"),
        ("#b42318", "Rouge"), ("#be185d", "Rose"), ("#7e22ce", "Violet"), ("#4338ca", "Indigo"), ("#4b5563", "Gris"), ("#1f2937", "Ardoise"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    AvatarView(symbol: draft.symbol, color: Color(hex: draft.color) ?? Palette.accent, size: 96)
                    grid(Self.colors, id: \.hex) { color in
                        choice(isOn: draft.color == color.hex) { draft.color = color.hex } label: {
                            Circle().fill(Color(hex: color.hex) ?? .clear).padding(6)
                        }
                        .accessibilityLabel(color.name)
                    }
                    grid(Self.symbols, id: \.id) { symbol in
                        choice(isOn: draft.symbol == symbol.id) { draft.symbol = symbol.id } label: {
                            Image(systemName: symbol.id).font(.system(size: cell * 0.45)).frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Palette.card, in: .circle).padding(4)
                        }
                        .accessibilityLabel(symbol.name)
                        .accessibilityIdentifier(symbol.id)
                    }
                }
                .padding(20)
            }
            .foregroundStyle(Palette.text)
            .background(Palette.background)
            .navigationTitle("Avatar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
    }

    private func grid<Item, ID: Hashable>(_ items: [Item], id: KeyPath<Item, ID>, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 8)], spacing: 8) { ForEach(items, id: id, content: content) }
    }

    private func choice(isOn: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label().frame(width: cell, height: cell).overlay { if isOn { Circle().stroke(Palette.text, lineWidth: 2.5) } }.contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The voices of the server, those of the iPhone's language first.
struct VoiceSheet: View {
    @Binding var voice: String?
    let voices: [ServerVoice]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty { Section { line("Par défaut", nil) }.listRowBackground(Palette.card) }
                ForEach(groups, id: \.language) { group in
                    Section(group.name) { ForEach(group.voices) { line($0.shortName, $0.id) } }.listRowBackground(Palette.card)
                }
            }
            .foregroundStyle(Palette.text, Palette.muted)
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .overlay { if !query.isEmpty, groups.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, prompt: "Langue ou prénom")
            .navigationTitle("Voix")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer", systemImage: "xmark") { dismiss() } } }
        }
    }

    private struct Group { var language: String, name: String, voices: [ServerVoice] }

    private var groups: [Group] {
        let mine = Locale.current.language.languageCode?.identifier ?? "fr"
        return Dictionary(grouping: voices, by: \.language).map { language, voices in
            Group(language: language, name: (Locale.current.localizedString(forIdentifier: language) ?? language).capitalizedFirst,
                  voices: voices.sorted { $0.shortName < $1.shortName })
        }
        .compactMap { group in
            guard !query.isEmpty, !group.name.localizedStandardContains(query) else { return group }
            let found = group.voices.filter { $0.shortName.localizedStandardContains(query) }
            return found.isEmpty ? nil : Group(language: group.language, name: group.name, voices: found)
        }
        .sorted { ($0.language.hasPrefix(mine) ? 0 : 1, $0.name) < ($1.language.hasPrefix(mine) ? 0 : 1, $1.name) }
    }

    private func line(_ name: String, _ id: String?) -> some View {
        Button {
            voice = id
            dismiss()
        } label: {
            HStack {
                Text(name)
                Spacer()
                if voice == id { Image(systemName: "checkmark").foregroundStyle(Palette.link).accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(voice == id ? .isSelected : [])
    }
}
