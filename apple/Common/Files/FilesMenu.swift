import SubaCore
import SubaUI
import SwiftUI

/// What the menu of the files says. It stays from one launch to the next.
struct FileChoices: DynamicProperty {
    enum Layout: String { case grid, list }

    @AppStorage(Preferences.filesLayout) var layout = Layout.grid
    @AppStorage(Preferences.filesOrder) var order = FileQuery.Order.date
    @AppStorage(Preferences.filesKind) var kind: File.Kind?
    @AppStorage(Preferences.filesAgent) var agent: String?
    @AppStorage(Preferences.filesConversation) var conversation: String?

    /// Without an agent or a conversation that are not there any more.
    @MainActor func query(_ text: String, in folder: String?, _ client: Client) -> FileQuery {
        FileQuery(text: text, kind: kind, folder: folder, agent: agent.flatMap(client.agent)?.id,
                  conversation: conversation.flatMap { try? client.store.conversation($0) }.flatMap { $0.locked ? nil : $0.id }, order: order)
    }
}

/// At the top right of the files.
struct FilesMenu: View {
    let conversations: [Conversation]
    /// Null: this server has no folders, or this is one of them.
    let addFolder: (() -> Void)?
    let select: () -> Void
    @Environment(Client.self) private var client
    private var choices = FileChoices()

    init(conversations: [Conversation], addFolder: (() -> Void)?, select: @escaping () -> Void) {
        (self.conversations, self.addFolder, self.select) = (conversations, addFolder, select)
    }

    var body: some View {
        Menu("Options", systemImage: "ellipsis") {
            Picker("Affichage", selection: choices.$layout) {
                Label("Grille", systemImage: "square.grid.2x2").tag(FileChoices.Layout.grid)
                Label("Liste", systemImage: "list.bullet").tag(FileChoices.Layout.list)
            }
            Section {
                if let addFolder { Button("Nouveau dossier", systemImage: "folder.badge.plus", action: addFolder).disabled(client.isOffline) }
                Menu("Filtrer", systemImage: "line.3.horizontal.decrease") { FilePickers(conversations: conversations) }
                Menu {
                    Picker("Trier par", selection: choices.$order) {
                        ForEach(FileQuery.Order.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                } label: {
                    Text("Trier par")
                    Text(choices.order.name)  // iOS writes it under the first one
                    Image(systemName: "arrow.up.arrow.down")
                }
                Button("Sélectionner", systemImage: "checkmark.circle", action: select)
            }
        }
        .menuOrder(.fixed)
    }
}

/// What to show, in a menu.
struct FilePickers: View {
    let conversations: [Conversation]
    @Environment(Client.self) private var client
    private var choices = FileChoices()

    /// More would not be a menu any more.
    private static let limit = 20

    init(conversations: [Conversation]) { self.conversations = conversations }

    var body: some View {
        Picker("Type", selection: choices.$kind) {
            Text("Tout").tag(File.Kind?.none)
            ForEach(File.Kind.several, id: \.self) { Label($0.names, systemImage: $0.symbol).tag(File.Kind?.some($0)) }
        }
        Section {
            if client.agents.count > 1 {
                Picker("Agent", systemImage: "person.crop.circle", selection: choices.$agent) {
                    Text("Tous").tag(String?.none)
                    ForEach(client.agents) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
                }
                .pickerStyle(.menu)
            }
            if !conversations.isEmpty {
                Picker("Discussion", systemImage: "bubble", selection: choices.$conversation) {
                    Text("Toutes").tag(String?.none)
                    ForEach(conversations.prefix(Self.limit)) { Text(verbatim: $0.title).tag(String?.some($0.id)) }
                }
                .pickerStyle(.menu)
            }
        }
    }
}

/// What is filtered, for as long as it is: a touch takes it away.
struct FileFilters: View {
    @Environment(Client.self) private var client
    private var choices = FileChoices()

    var body: some View {
        let query = choices.query("", in: nil, client)
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if let kind = query.kind { chip(Text(kind.names)) { choices.kind = nil } }
                if let agent = query.agent.flatMap(client.agent) { chip(Text(verbatim: agent.name)) { choices.agent = nil } }
                if let conversation = query.conversation.flatMap({ try? client.store.conversation($0) }) {
                    chip(Text(verbatim: conversation.title)) { choices.conversation = nil }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func chip(_ name: Text, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 7) {
                name.lineLimit(1).frame(maxWidth: 240)
                Image(systemName: "xmark").imageScale(.small).foregroundStyle(Palette.muted)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 15)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(Palette.card, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(Text("Retirer le filtre \(name)"))
        .accessibilityIdentifier("filter")
    }
}

/// Where to put some files.
struct FolderMenu<Label: View>: View {
    let folders: [FilePage.Folder]
    /// Where they are.
    let current: Set<String>
    let put: (String?) -> Void
    let add: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            Button("Nouveau dossier", systemImage: "folder.badge.plus", action: add)
            if !current.isEmpty { Button("Sortir du dossier", systemImage: "folder.badge.minus") { put(nil) } }
            Section {
                ForEach(folders.filter { current != [$0.name] }) { folder in
                    Button { put(folder.name) } label: { SwiftUI.Label { Text(verbatim: folder.name) } icon: { Image(systemName: "folder") } }
                }
            }
        } label: { label }
        .menuOrder(.fixed)
    }
}

extension View {
    /// Before some files are deleted for good.
    func deletes(_ files: Binding<[File]?>, _ delete: @escaping ([File]) -> Void) -> some View {
        let some = files.wrappedValue ?? []
        return confirmationDialog(
            some.count == 1 ? Text("Supprimer « \(some[0].title) » ?") : Text("Supprimer \(some.count) fichiers ?"),
            isPresented: Binding { files.wrappedValue != nil } set: { if !$0 { files.wrappedValue = nil } }, titleVisibility: .visible,
            presenting: files.wrappedValue
        ) { files in
            Button("Supprimer", role: .destructive) { delete(files) }
        } message: { files in
            Text(files.count == 1 ? "Il est effacé du serveur et de tes appareils. Le message d’où il vient reste."
                : "Ils sont effacés du serveur et de tes appareils. Les messages d’où ils viennent restent.")
        }
    }
}

extension Errand {
    func delete(_ files: [File], from list: FileList?, then: @escaping () -> Void) {
        run([.invalid: String(localized: "Ton serveur est trop ancien pour supprimer des fichiers.")]) {
            try await list?.delete(files.map(\.id))
            then()
        }
    }
}

extension File.Kind {
    /// Those that can be looked for.
    fileprivate static let several: [Self] = [.page, .image, .video, .document, .audio, .voice]

    var names: LocalizedStringKey {
        switch self {
        case .page: "Pages"
        case .image: "Images"
        case .video: "Vidéos"
        case .document, .unknown: "Documents"
        case .audio: "Sons"
        case .voice: "Vocaux"
        }
    }
}

extension FileQuery.Order {
    var name: LocalizedStringKey {
        switch self {
        case .date: "Date"
        case .name: "Nom"
        case .size: "Taille"
        }
    }
}
