import SubaCore
import SubaUI
import SwiftUI

/// The files of every conversation, but the locked ones.
struct FilesScreen: View {
    @Environment(Client.self) private var client
    @Environment(Router.self) private var router
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var list: FileList?
    @State private var opener = FileOpener()
    @State private var query = FileList.Query()

    private struct Moment: Equatable {
        var query: FileList.Query
        var isConnected: Bool
        var isShown: Bool
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    KindBar(kind: $query.kind)
                    if let list {
                        if list.files.isEmpty, list.isLoaded { empty(list) } else { grid(list) }
                    }
                }
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await list?.load(query) }
            .background { Palette.background.ignoresSafeArea() }
            .offlineBanner(client)
            .navigationTitle("Fichiers")
            .toolbarTitleDisplayMode(.inlineLarge)
            .searchable(text: $query.text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Rechercher un fichier")
        }
        .opensFiles(with: opener, onReply: reply, onChange: change)
        // Again when the tab comes back, and when the server does.
        .task(id: Moment(query: query, isConnected: client.isConnected, isShown: router.tab == .files)) {
            let list = list ?? FileList(client)
            self.list = list
            guard router.tab == .files else { return }
            if !query.text.isEmpty { guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return } }
            await list.load(query)
        }
    }

    // MARK: The grid

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    private func grid(_ list: FileList) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(list.files) { file in
                FileTile(file: file, about: about(file)) { opener.open(file, in: client.files) }
                    .contextMenu {
                        if let conversation = file.conversation {
                            Button("Voir dans la discussion", systemImage: "bubble") { router.open(conversation: conversation, at: file.message) }
                        }
                        Button("Ouvrir", systemImage: "eye") { opener.open(file, in: client.files) }
                        if file.kind == .page { Button("Demander une modification", systemImage: "pencil") { change(file) } }
                    }
                    .onAppear { if file.id == list.files.last?.id { Task { await list.loadMore() } } }
            }
            if list.isLoadingMore { ProgressView().padding().gridCellColumns(columns.count) }
        }
        .padding(.horizontal, 16)
    }

    /// « Page · Coach », « Image · toi ».
    private func about(_ file: File) -> String {
        let author: String? = if file.role == .user {
            String(localized: "toi")
        } else {
            file.conversation.flatMap { try? client.store.conversation($0) }.flatMap { client.agent($0.agent)?.name }
        }
        return [file.kind.name, author].compactMap(\.self).joined(separator: " · ")
    }

    @ViewBuilder private func empty(_ list: FileList) -> some View {
        Group {
            if query != .init(), !list.hasFailed {
                Text(query.text.isEmpty ? "Rien de ce type pour l’instant." : "Aucun fichier ne s’appelle « \(query.text) ».")
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 30)
            } else if list.hasFailed {
                ContentUnavailableView("Pas de connexion", systemImage: "wifi.slash", description: Text(
                    "Tes fichiers sont sur ton serveur. Ils s’afficheront dès qu’il sera joint."))
            } else {
                ContentUnavailableView("Aucun fichier", systemImage: "folder", description: Text(
                    "Ce que tu envoies et ce que tes agents préparent se retrouvera ici."))
            }
        }
        .foregroundStyle(Palette.text, Palette.muted)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 30)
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

/// « Tout », then each kind.
private struct KindBar: View {
    @Binding var kind: File.Kind?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(nil, "Tout")
                chip(.page, "Pages")
                chip(.image, "Images")
                chip(.video, "Vidéos")
                chip(.document, "Documents")
                chip(.audio, "Sons")
                chip(.voice, "Vocaux")
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ value: File.Kind?, _ name: LocalizedStringKey) -> some View {
        let isOn = kind == value
        return Button { kind = value } label: {
            Text(name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isOn ? Palette.background : Palette.text)
                .padding(.horizontal, 15)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .background(isOn ? Palette.text : Palette.card, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct FileTile: View {
    let file: File
    let about: String
    let open: () -> Void
    @Environment(Client.self) private var client
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                FilePreview(file, in: client.files)
                    .frame(height: 104)
                    .transfer(client.files.transfer(file.id))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.title).font(.subheadline.weight(.semibold)).truncationMode(.middle)
                    Text(verbatim: about).font(.footnote).foregroundStyle(Palette.muted)
                }
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
            .foregroundStyle(Palette.text)
            .background(Palette.card)
            .clipShape(.rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.line) }  // a white document on white
            .contentShape([.interaction, .contextMenuPreview], .rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(file.title), \(about)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("tile")
    }
}
