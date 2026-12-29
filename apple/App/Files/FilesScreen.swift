import SubaCore
import SubaUI
import SwiftUI

/// The files of every conversation, but the locked ones.
struct FilesScreen: View {
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @State private var opener = FileOpener()

    var body: some View {
        NavigationStack {
            FileBrowser(folder: nil, opener: opener, change: change)
                .navigationDestination(for: FilePage.Folder.self) { FileBrowser(folder: $0.name, opener: opener, change: change) }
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

/// The folders, then the files that are in none, or what a folder has.
private struct FileBrowser: View {
    let folder: String?
    let opener: FileOpener
    let change: (File) -> Void
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var list: FileList?
    @State private var text = ""
    /// Null: nothing is being selected. They stay while something else is looked for.
    @State private var chosen: [File]?
    /// The folder that is being made, whose files are chosen.
    @State private var newFolder: String?
    /// What goes in the folder whose name is asked for. Empty: they are chosen next.
    @State private var naming: [File]?
    /// Those that the user is asked about.
    @State private var deleting: [File]?
    @State private var name = ""
    @State private var errand = Errand()
    @State private var shared: Shared?
    private var choices = FileChoices()

    private struct Shared: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    private struct Moment: Equatable {
        var query: FileQuery
        var isConnected: Bool
        var isShown: Bool
    }

    init(folder: String?, opener: FileOpener, change: @escaping (File) -> Void) {
        (self.folder, self.opener, self.change) = (folder, opener, change)
    }

    private var query: FileQuery { choices.query(text, in: folder, client) }

    private var title: Text { (newFolder ?? folder).map { Text(verbatim: $0) } ?? Text("Fichiers") }

    var body: some View {
        let query = query
        ScrollView {
            VStack(spacing: 14) {
                if query.isFiltered { FileFilters() }
                if let list {
                    let folders = folder == nil && !query.isNarrowed ? list.folders ?? [] : []
                    if !list.files.isEmpty || !folders.isEmpty {
                        content(list, folders)
                    } else if list.isLoaded {
                        empty(list)
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await list?.load(query) }
        .background { Palette.background.ignoresSafeArea() }
        .offlineBanner(client)
        .navigationTitle(title)
        .toolbarTitleDisplayMode(folder == nil ? .inlineLarge : .inline)
        .toolbar {
            if chosen == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    FilesMenu(conversations: list?.conversations ?? [], addFolder: folder == nil && list?.folders != nil ? { naming = [] } : nil) { chosen = [] }
                }
            } else {
                ToolbarItemGroup(placement: .bottomBar) { selectionBar }
            }
        }
        .toolbarVisibility(chosen == nil ? .automatic : .hidden, for: .tabBar)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Rechercher un fichier")
        .alert("Nouveau dossier", isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }, presenting: naming) { files in
            TextField("Nom", text: $name)
            Button("Annuler", role: .cancel) { name = "" }
            Button("Continuer") { make(files) }.disabled(FilePage.Folder.name(name) == nil)
        }
        .deletes($deleting) { files in errand.delete(files, from: list) { leave() } }
        .alert(errand)
        .sheet(item: $shared) { ShareSheet(urls: $0.urls) }
        .animation(.easeOut(duration: 0.2), value: chosen == nil)
        // Again when the tab comes back, and when the server does.
        .task(id: Moment(query: query, isConnected: client.isConnected, isShown: router.tab == .files)) {
            let list = list ?? FileList(client)
            self.list = list
            guard router.tab == .files else { return }
            if !text.isEmpty { guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return } }
            await list.load(query)
        }
    }

    // MARK: The files

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: choices.layout == .list || typeSize.isAccessibilitySize ? 1 : 2)
    }

    private func content(_ list: FileList, _ folders: [FilePage.Folder]) -> some View {
        let isGrid = choices.layout == .grid
        return VStack(spacing: isGrid ? 12 : 0) {
            if !folders.isEmpty {
                LazyVGrid(columns: columns, spacing: isGrid ? 12 : 0) {
                    ForEach(folders) { FolderLink(folder: $0, layout: choices.layout) }
                }
                .disabled(chosen != nil)
                .opacity(chosen == nil ? 1 : 0.4)
            }
            LazyVGrid(columns: columns, spacing: isGrid ? 12 : 0) {
                ForEach(list.files) { file in
                    item(file, list)
                        .contextMenu { if chosen == nil { menu(file, list) } }
                        .onAppear { if file.id == list.files.last?.id { Task { await list.loadMore() } } }
                }
            }
            if list.isLoadingMore { ProgressView().padding() }
        }
        .padding(.horizontal, isGrid ? 16 : 0)
    }

    @ViewBuilder private func item(_ file: File, _ list: FileList) -> some View {
        let isChosen = chosen?.contains { $0.id == file.id }, about = about(file, list)
        if choices.layout == .grid {
            FileTile(file: file, about: about, isChosen: isChosen) { touch(file) }
        } else {
            let detail = choices.order == .size ? Int64(file.size).formatted(.byteCount(style: .file)) : file.createdAt.short
            FileLine(file: file, about: about, detail: detail, isChosen: isChosen) { touch(file) }
        }
    }

    @ViewBuilder private func menu(_ file: File, _ list: FileList) -> some View {
        if let conversation = file.conversation {
            Button("Voir dans la discussion", systemImage: "bubble") { router.open(conversation: conversation, at: file.message) }
        }
        Button("Ouvrir", systemImage: "eye") { opener.open(file, in: client.files) }
        if file.kind == .page { Button("Demander une modification", systemImage: "pencil") { change(file) } }
        if let folders = list.folders {
            FolderMenu(folders: folders, current: Set([file.folder].compactMap(\.self)), put: { put([file], in: $0) }, add: { naming = [file] }) {
                Label("Ranger", systemImage: "folder")
            }
            .disabled(client.isOffline)
        }
        Button("Supprimer", systemImage: "trash", role: .destructive) { deleting = [file] }.disabled(client.isOffline || errand.isRunning)
    }

    /// « Page · Coach », « Image · toi ».
    private func about(_ file: File, _ list: FileList) -> String {
        let author = file.role == .user ? String(localized: "toi") : list.conversation(of: file).flatMap { client.agent($0.agent)?.name }
        return [file.kind.name, author].compactMap(\.self).joined(separator: " · ")
    }

    private func empty(_ list: FileList) -> some View {
        Group {
            if query.isNarrowed || folder != nil, !list.hasFailed {
                Text(text.isEmpty ? "Rien de ce type pour l’instant." : "Aucun fichier ne s’appelle « \(text) ».")
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 30)
            } else if list.hasFailed {
                ContentUnavailableView("Pas de connexion", systemImage: "wifi.slash", description: Text(
                    "Tes fichiers sont sur ton serveur. Ils s’afficheront dès qu’il sera joint."))
            } else {
                ContentUnavailableView { Label { Text("Aucun fichier") } icon: { Icon.files.sized(56) } } description: {
                    Text("Ce que tu envoies et ce que tes agents préparent se retrouvera ici.")
                }
            }
        }
        .foregroundStyle(Palette.text, Palette.muted)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 30)
    }

    // MARK: Several files

    @ViewBuilder private var selectionBar: some View {
        let chosen = chosen ?? []
        Button("Annuler") { stop() }
        Spacer()
        if let newFolder {
            Button("Créer") { put(chosen, in: newFolder) }.disabled(chosen.isEmpty || errand.isRunning)
        } else {
            if let folders = list?.folders {
                FolderMenu(folders: folders, current: Set(chosen.compactMap(\.folder)), put: { put(chosen, in: $0) }, add: { naming = chosen }) {
                    Text("Ranger")
                }
                .disabled(chosen.isEmpty || errand.isRunning || client.isOffline)
                Spacer()
            }
            Button("Supprimer", systemImage: "trash", role: .destructive) { deleting = chosen }
                .disabled(chosen.isEmpty || errand.isRunning || client.isOffline)
            Spacer()
            if errand.isRunning {
                ProgressView()
            } else {
                // In words, there is no room for it: iOS would put it away behind « … ».
                Button("Partager", systemImage: "square.and.arrow.up") { share(chosen) }.disabled(chosen.isEmpty)
                    .accessibilityLabel(chosen.isEmpty ? "Partager" : "Partager \(chosen.count)")
            }
        }
    }

    private func touch(_ file: File) {
        guard var chosen else { return opener.open(file, in: client.files) }
        if let index = chosen.firstIndex(where: { $0.id == file.id }) { chosen.remove(at: index) } else { chosen.append(file) }
        self.chosen = chosen
    }

    private func stop() { (chosen, newFolder) = (nil, nil) }

    private func make(_ files: [File]) {
        guard let folder = FilePage.Folder.name(name) else { return }
        name = ""
        if files.isEmpty { (newFolder, chosen) = (folder, []) } else { put(files, in: folder) }
    }

    private func put(_ files: [File], in folder: String?) {
        errand.run {
            try await list?.put(files.map(\.id), in: folder)
            leave()
        }
    }

    private func leave() {
        stop()
        // There is no empty folder.
        if folder != nil, list?.files.isEmpty == true, !query.isNarrowed { dismiss() }
    }

    /// Those that are not on the iPhone come first.
    private func share(_ files: [File]) {
        errand.run {
            do {
                var urls: [URL] = []
                for file in files { urls.append(try await client.files.whole(file)) }
                if chosen != nil { (shared, chosen) = (Shared(urls: urls), nil) }
            } catch let problem as FileProblem {
                errand.problem = problem.words
            }
        }
    }
}
