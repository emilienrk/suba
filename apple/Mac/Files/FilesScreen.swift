import SubaCore
import SubaUI
import SwiftUI

/// The files of every conversation, but the locked ones.
struct FilesScreen: View {
    let window: WindowState
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var opener = FileOpener()
    /// Not a `NavigationStack`: SwiftUI stops the app when one gives its place to that of the conversations, whose path has another type.
    @State private var folder: String?

    var body: some View {
        FileBrowser(folder: folder, window: window, opener: opener, change: change) { folder = $0 }
            .id(folder)
            .toolbar {
                if folder != nil {
                    ToolbarItem(placement: .navigation) {
                        Button("Tous les fichiers", systemImage: "chevron.left") { folder = nil }.keyboardShortcut("[").help("Tous les fichiers")
                    }
                }
            }
            .opensFiles(with: opener, onReply: reply, onChange: change)
    }

    // MARK: From a page

    private func reply(_ file: File, _ text: String) {
        guard let conversation = file.conversation else { return }
        router.propose(text, in: conversation, client.store)
    }

    /// In a new conversation with the same agent, where the page is already attached.
    private func change(_ file: File) {
        let agent = file.conversation.flatMap { try? client.store.conversation($0) }?.agent ?? client.agents.first?.id
        guard let agent else { return }
        router.newConversation(with: agent, about: file, client)
    }
}

/// A folder or a file, side by side as in the Finder.
enum FileEntry: Identifiable {
    case folder(FilePage.Folder)
    case file(File)

    var id: String {
        switch self {
        case .folder(let folder): "folder:\(folder.name)"
        case .file(let file): file.id
        }
    }

    var file: File? { if case .file(let file) = self { file } else { nil } }

    // What the columns are sorted by.
    var name: String {
        switch self {
        case .folder(let folder): folder.name
        case .file(let file): file.title
        }
    }

    var date: Date { file?.createdAt ?? .distantPast }
    var size: Int { file?.size ?? 0 }
}

/// The folders, then the files that are in none, or what a folder has.
private struct FileBrowser: View {
    let folder: String?
    let window: WindowState
    let opener: FileOpener
    let change: (File) -> Void
    /// Null: back to all of them.
    let go: (String?) -> Void
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @Environment(\.appearsActive) private var isActive
    @State private var list: FileList?
    @State private var text = ""
    @State private var selection: Set<String> = []
    /// What goes in the folder whose name is asked for.
    @State private var naming: [File]?
    /// Those that the user is asked about.
    @State private var deleting: [File]?
    @State private var name = ""
    @State private var errand = Errand()
    @FocusState private var isSearching: Bool
    private var choices = FileChoices()

    private struct Moment: Equatable {
        var query: FileQuery
        var isConnected: Bool
        var isActive: Bool
        var refreshes: Int
    }

    init(folder: String?, window: WindowState, opener: FileOpener, change: @escaping (File) -> Void, go: @escaping (String?) -> Void) {
        (self.folder, self.window, self.opener, self.change, self.go) = (folder, window, opener, change, go)
    }

    private var query: FileQuery { choices.query(text, in: folder, client) }

    private var entries: [FileEntry] {
        guard let list else { return [] }
        let folders = folder == nil && !query.isNarrowed ? list.folders ?? [] : []
        return folders.map(FileEntry.folder) + list.files.map(FileEntry.file)
    }

    var body: some View {
        let query = query, entries = entries
        Group {
            if entries.isEmpty {
                if let list, list.isLoaded { empty(list) } else { Color.clear }
            } else if choices.layout == .grid {
                FileGrid(entries: entries, selection: $selection, about: about, open: open, menu: menu, more: more)
            } else {
                FileTable(entries: entries, selection: $selection, about: about, open: open, menu: menu, more: more)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { if list?.isLoadingMore == true { ProgressView().controlSize(.small).padding() } }
        .background { Palette.background.ignoresSafeArea() }
        .offlineBanner(client)
        .navigationTitle(folder.map { Text(verbatim: $0) } ?? Text("Fichiers"))
        .navigationSubtitle(filters(query))
        .toolbar {
            ToolbarItem { options }
            ToolbarItem {
                Picker("Affichage", selection: choices.$layout) {
                    Label("Grille", systemImage: "square.grid.2x2").tag(FileChoices.Layout.grid)
                    Label("Liste", systemImage: "list.bullet").tag(FileChoices.Layout.list)
                }
                .pickerStyle(.segmented)
            }
        }
        .searchable(text: $text, prompt: "Rechercher un fichier")
        .searchFocused($isSearching)
        .onChange(of: window.wanted, initial: true) {
            guard window.wanted == .files else { return }
            (isSearching, window.wanted) = (true, nil)
        }
        .alert("Nouveau dossier", isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }, presenting: naming) { files in
            TextField("Nom", text: $name)
            Button("Annuler", role: .cancel) { name = "" }
            Button("Créer") {
                FilePage.Folder.name(name).map { put(files, in: $0) }
                name = ""
            }
            .disabled(FilePage.Folder.name(name) == nil)
        }
        .deletes($deleting) { files in errand.delete(files, from: list) { leave() } }
        .alert(errand)
        // Again when the user comes back to the app, and when the server does.
        .task(id: Moment(query: query, isConnected: client.isConnected, isActive: isActive, refreshes: window.refreshes)) {
            let list = list ?? FileList(client)
            self.list = list
            if !text.isEmpty { guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return } }
            await list.load(query)
        }
    }

    // MARK: What is shown

    private var options: some View {
        Menu {
            FilePickers(conversations: list?.conversations ?? [])
            if query.isFiltered { Button("Retirer les filtres") { (choices.kind, choices.agent, choices.conversation) = (nil, nil, nil) } }
            Divider()
            Picker("Trier par", selection: choices.$order) { ForEach(FileQuery.Order.allCases, id: \.self) { Text($0.name).tag($0) } }
        } label: {
            Label("Filtrer et trier", systemImage: query.isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .help("Filtrer et trier")
    }

    /// « Images · Coach ». Empty: everything is there.
    private func filters(_ query: FileQuery) -> Text {
        let conversation = query.conversation.flatMap { try? client.store.conversation($0) }?.title
        let names = [query.kind.map { Text($0.names) }, query.agent.flatMap(client.agent).map { Text(verbatim: $0.name) }, conversation.map { Text(verbatim: $0) }]
        let some = names.compactMap { $0 }
        return some.dropFirst().reduce(some.first ?? Text(verbatim: "")) { Text("\($0) · \($1)") }
    }

    /// « Page · Coach », « Image · toi ».
    private func about(_ file: File) -> String {
        let author = file.role == .user ? String(localized: "toi") : list?.conversation(of: file).flatMap { client.agent($0.agent)?.name }
        return [file.kind.name, author].compactMap(\.self).joined(separator: " · ")
    }

    private func more() { Task { await list?.loadMore() } }

    @ViewBuilder private func empty(_ list: FileList) -> some View {
        if list.hasFailed {
            ContentUnavailableView("Pas de connexion", systemImage: "wifi.slash", description: Text(
                "Tes fichiers sont sur ton serveur. Ils s’afficheront dès qu’il sera joint."))
        } else if query.isNarrowed || folder != nil {
            Text(text.isEmpty ? "Rien de ce type pour l’instant." : "Aucun fichier ne s’appelle « \(text) ».").foregroundStyle(Palette.muted)
        } else {
            ContentUnavailableView { Label { Text("Aucun fichier") } icon: { Icon.files.sized(48) } } description: {
                Text("Ce que tu envoies et ce que tes agents préparent se retrouvera ici.")
            }
        }
    }

    // MARK: What can be done

    private func open(_ entry: FileEntry) {
        switch entry {
        case .folder(let folder): go(folder.name)
        case .file(let file): opener.open(file, in: client.files)
        }
    }

    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        let entries = entries.filter { ids.contains($0.id) }, files = entries.compactMap(\.file)
        if entries.count == 1 { Button("Ouvrir", systemImage: "eye") { open(entries[0]) } }
        if files.count == 1, let conversation = files[0].conversation {
            Button("Voir dans la discussion", systemImage: "bubble") { router.open(conversation: conversation, at: files[0].message) }
        }
        if files.count == 1, files[0].kind == .page { Button("Demander une modification", systemImage: "pencil") { change(files[0]) } }
        if !files.isEmpty {
            Divider()
            if let folders = list?.folders {
                FolderMenu(folders: folders, current: Set(files.compactMap(\.folder)), put: { put(files, in: $0) }, add: { naming = files }) {
                    Label("Ranger", systemImage: "folder")
                }
                .disabled(client.isOffline || errand.isRunning)
            }
            Button("Enregistrer sous…", systemImage: "square.and.arrow.down") {
                run { try await Export.save(files.map(\.name)) { try await whole(files) } }
            }
            Button("Partager…", systemImage: "square.and.arrow.up") { run { Export.share(try await whole(files)) } }
            Divider()
            Button("Supprimer", systemImage: "trash", role: .destructive) { deleting = files }.disabled(client.isOffline || errand.isRunning)
        }
    }

    private func put(_ files: [File], in folder: String?) {
        errand.run {
            try await list?.put(files.map(\.id), in: folder)
            leave()
        }
    }

    private func leave() {
        selection = []
        // There is no empty folder.
        if folder != nil, list?.files.isEmpty == true, !query.isNarrowed { go(nil) }
    }

    private func whole(_ files: [File]) async throws -> [URL] {
        var urls: [URL] = []
        for file in files { urls.append(try await client.files.whole(file)) }
        return urls
    }

    private func run(_ work: @escaping () async throws -> Void) {
        errand.run { do { try await work() } catch let problem as FileProblem { errand.problem = problem.words } catch is CancellationError {} }
    }
}
