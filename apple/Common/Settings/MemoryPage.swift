import SubaCore
import SubaUI
import SwiftUI

/// Each fact, with the words that it comes from.
struct MemoryPage: View {
    @Environment(Client.self) private var client
    @State private var memory = Remote<Memory>()
    @State private var edited: Edited?
    @State private var errand = Errand()

    fileprivate struct Edited: Identifiable {
        /// Null: the general memory.
        var agent: Agent?
        var file: String
        /// Null: a new one.
        var fact: Memory.Fact?
        let id = UUID()
    }

    var body: some View {
        SettingsForm {
            Group {
                RemoteRow(remote: memory, retry: load)
                if let known = memory.value {
                    ForEach(known.files) { file in Section(Self.title(file.name)) { facts(of: nil, file) } }
                    ForEach(known.agents ?? []) { own in
                        if let agent = client.agent(own.id) {
                            Section { ForEach(own.files) { facts(of: agent, $0) } } header: {
                                HStack(spacing: 8) { AvatarView(agent.avatar, size: 24); Text(agent.name) }
                            }
                        }
                    }
                    if !known.history.isEmpty {
                        Section { NavigationLink("Historique", value: SettingsPage.memoryHistory).accessibilityIdentifier("history") }
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .navigationTitle("Mémoire")
        .inlineTitle()
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .sheet(item: $edited) { FactSheet(edited: $0) { memory.show($0) } }
        .alert(errand)
    }

    @ViewBuilder private func facts(of agent: Agent?, _ file: Memory.Document) -> some View {
        ForEach(Array(file.known.enumerated()), id: \.offset) { _, fact in
            Button { edited = Edited(agent: agent, file: file.name, fact: fact) } label: {
                if fact.isTitle { Text(fact.words).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.muted) } else { FactRow(text: fact.words, quotes: fact.quotes) }
            }
                .accessibilityIdentifier("fact")
        }
        if file.known.isEmpty { Text("Rien pour l’instant").foregroundStyle(Palette.muted) }
        Button("Ajouter un fait", systemImage: "plus") { edited = Edited(agent: agent, file: file.name) }.foregroundStyle(Palette.link)
    }

    private func load() async { await memory.load(client.api.memory) }

    fileprivate static func title(_ file: String) -> LocalizedStringKey {
        switch file {
        case "USER.md": "Toi"
        case "MEMORY.md": "Le reste"
        default: "\(file)"
        }
    }
}

/// What the agents learnt, merged and removed, to take any of it back.
struct MemoryHistoryPage: View {
    @Environment(Client.self) private var client
    @State private var memory = Remote<Memory>()
    @State private var errand = Errand()

    var body: some View {
        SettingsForm {
            Group {
                RemoteRow(remote: memory, retry: load)
                if let known = memory.value {
                    if known.history.isEmpty { Text("Rien pour l’instant").foregroundStyle(Palette.muted) }
                    ForEach(known.history, id: \.change.id) { change($0.change, of: $0.agent) }
                }
            }
            .buttonStyle(.plain)
        }
        .navigationTitle("Historique")
        .inlineTitle()
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .alert(errand)
    }

    private func load() async { await memory.load(client.api.memory) }

    private func change(_ change: Memory.Change, of agent: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text([agent.flatMap(client.agent)?.name, change.when].compactMap(\.self).joined(separator: " · ")).font(.footnote).foregroundStyle(Palette.muted)
            if !change.before.isEmpty { Text(change.before.split(separator: "\n").map { Memory.Fact.words(String($0)) }.joined(separator: "\n")).strikethrough().foregroundStyle(Palette.muted).accessibilityLabel("Retiré : \(change.before)") }
            if !change.after.isEmpty { FactRow(text: Memory.Fact.words(change.after), quotes: change.quotes) }
            Button("Annuler", systemImage: "arrow.uturn.backward") {
                errand.run([
                    .conflict: String(localized: "Ce fait a encore changé depuis : modifie-le directement."),
                    .tooLarge: String(localized: "La mémoire est pleine. Raccourcis un fait, ou supprimes-en un."),
                ]) {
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
            if !quotes.isEmpty {
                // Several lines beside a button lose their end otherwise.
                Text(quotes.quoted).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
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
                    TextField("Un fait", text: $text, prompt: Text("Parle français, réponses courtes"), axis: .vertical).labelsHidden().lineLimit(2...10).accessibilityIdentifier("text")
                } footer: {
                    Group {
                        if let agent = edited.agent { Text("Une phrase courte. \(agent.name) la lira au prochain message.") } else {
                            Text("Une phrase courte. Tes agents la liront au prochain message.")
                        }
                    }
                    .foregroundStyle(Palette.muted)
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
                                if let agent = edited.agent { Text("\(agent.name) l’oublie dès le prochain message.") } else {
                                    Text("Tes agents l’oublient dès le prochain message.")
                                }
                            }
                    }
                }
            }
            .navigationTitle(edited.fact == nil ? "Nouveau fait" : "Un fait")
            .inlineTitle()
            .saves(with: errand, isReady: !isBlank && text != edited.fact?.words) { change(to: text) } cancel: { dismiss() }
        }
        .onAppear { text = edited.fact?.words ?? "" }
        .alert(errand)
    }

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func change(to text: String?) {
        errand.run([
            .conflict: String(localized: "Ce fait a changé entre-temps. Referme cette feuille pour voir où il en est."),
            .tooLarge: String(localized: "La mémoire est pleine. Raccourcis un fait, ou supprimes-en un."),
        ]) {
            onDone(try await client.api.changeFact(of: edited.agent?.id, in: edited.file, from: edited.fact?.text, to: text))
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
