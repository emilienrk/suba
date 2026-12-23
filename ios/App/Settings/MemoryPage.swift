import SubaCore
import SubaUI
import SwiftUI

/// Each fact, with the words that it comes from, and what the agents changed lately.
struct MemoryPage: View {
    @Environment(Client.self) private var client
    @State private var memory = Remote<Memory>()
    @State private var edited: Edited?
    @State private var errand = Errand()

    fileprivate struct Edited: Identifiable {
        var file: String
        /// Null: a new one.
        var fact: Memory.Fact?
        let id = UUID()
    }

    var body: some View {
        SettingsForm {
            RemoteRow(remote: memory, retry: load)
            if let known = memory.value {
                Section {} footer: { Text("Ce que tes agents savent de toi. Ils la partagent, si tu leur en donnes le droit.").foregroundStyle(Palette.muted) }
                ForEach(known.files) { file in
                    Section(Self.title(file.name)) {
                        ForEach(Array(file.known.enumerated()), id: \.offset) { _, fact in
                            Button { edited = Edited(file: file.name, fact: fact) } label: { FactRow(text: fact.text, quotes: fact.quotes) }
                                .accessibilityIdentifier("fact")
                        }
                        if file.known.isEmpty { Text("Rien pour l’instant").foregroundStyle(Palette.muted) }
                        Button("Ajouter un fait", systemImage: "plus") { edited = Edited(file: file.name) }.foregroundStyle(Palette.link)
                    }
                }
                if !known.changes.isEmpty {
                    Section("Modifications récentes") { ForEach(known.changes) { change($0) } }
                }
            }
        }
        .buttonStyle(.plain)
        .navigationTitle("Mémoire")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .sheet(item: $edited) { FactSheet(edited: $0) { memory.show($0) } }
        .alert(errand)
    }

    private func load() async { await memory.load(client.api.memory) }

    fileprivate static func title(_ file: String) -> LocalizedStringKey {
        switch file {
        case "USER.md": "Toi"
        case "MEMORY.md": "Le reste"
        default: "\(file)"
        }
    }

    private func change(_ change: Memory.Change) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(change.when).font(.footnote).foregroundStyle(Palette.muted)
            if !change.before.isEmpty { Text(change.before).strikethrough().foregroundStyle(Palette.muted).accessibilityLabel("Retiré : \(change.before)") }
            if !change.after.isEmpty { FactRow(text: change.after, quotes: change.quotes) }
            Button("Annuler", systemImage: "arrow.uturn.backward") {
                errand.run([.conflict: String(localized: "Ce fait a encore changé depuis : modifie-le directement.")]) {
                    memory.show(try await client.api.undoMemory(change.id))
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.link)
            .frame(minHeight: 36)
            .disabled(errand.isRunning || client.isOffline)
            .accessibilityIdentifier("undo")
        }
        .padding(.vertical, 4)
    }
}

private struct FactRow: View {
    let text: String
    let quotes: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
            if !quotes.isEmpty { Text(quotes.quoted).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(3) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .contentShape(.rect)
    }
}

private struct FactSheet: View {
    let edited: MemoryPage.Edited
    let onDone: (Memory) -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isDeleting = false
    @State private var errand = Errand()

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    TextField("Parle français, réponses courtes", text: $text, axis: .vertical).lineLimit(2...10).accessibilityIdentifier("text")
                } footer: {
                    Text("Une phrase courte. Tes agents la liront au prochain message.").foregroundStyle(Palette.muted)
                }
                if let quotes = edited.fact?.quotes, !quotes.isEmpty {
                    Section("Ce que tu avais écrit") { Text(quotes.quoted).foregroundStyle(Palette.muted).textSelection(.enabled) }
                }
                if edited.fact != nil {
                    Section {
                        Button("Supprimer ce fait", role: .destructive) { isDeleting = true }
                            .foregroundStyle(Palette.danger)
                            .confirmationDialog("Supprimer ce fait ?", isPresented: $isDeleting, titleVisibility: .visible) {
                                Button("Supprimer", role: .destructive) { change(to: nil) }
                            } message: {
                                Text("Tes agents l’oublient dès le prochain message.")
                            }
                    }
                }
            }
            .navigationTitle(edited.fact == nil ? "Nouveau fait" : "Un fait")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if errand.isRunning { ProgressView() } else {
                        Button("Enregistrer") { change(to: text) }.disabled(isBlank || text == edited.fact?.text)
                    }
                }
            }
        }
        .onAppear { text = edited.fact?.text ?? "" }
        .alert(errand)
    }

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func change(to text: String?) {
        errand.run([
            .conflict: String(localized: "Ce fait a changé entre-temps. Referme cette feuille pour voir où il en est."),
            .tooLarge: String(localized: "La mémoire est pleine. Raccourcis un fait, ou supprimes-en un."),
        ]) {
            onDone(try await client.api.changeFact(in: edited.file, from: edited.fact?.text, to: text))
            dismiss()
        }
    }
}

extension String {
    /// « … », one quote a line.
    fileprivate var quoted: String { replacing("“", with: "« ").replacing("”", with: " »") }
}

extension Memory.Change {
    /// The server writes « 2026-12-23 00:39 CET ».
    fileprivate var when: String {
        let style = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false)
        guard let moment = try? Date(date.prefix(16) + ":00", strategy: style).moment() else { return date }
        return moment.capitalizedFirst
    }
}
