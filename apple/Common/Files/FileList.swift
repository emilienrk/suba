import Observation
import SubaCore
import SwiftUI

/// The files of the server that a query asks for, by pages. The first page stays on the iPhone, for when there is no network.
@MainActor @Observable
final class FileList {
    private(set) var files: [File] = []
    /// Null: the server has none, or it has not said so yet.
    private(set) var folders: [FilePage.Folder]?
    /// Those that the files come from, the latest first.
    private(set) var conversations: [Conversation] = []
    /// The first answer has come, or there is none to wait for.
    private(set) var isLoaded = false
    private(set) var isLoadingMore = false
    /// The last attempt failed.
    private(set) var hasFailed = false
    /// What came so far, before the query picks among it.
    @ObservationIgnored private var found: [File] = []
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var query = FileQuery()
    @ObservationIgnored private let client: Client

    /// The server's own.
    private static let page = 40

    init(_ client: Client) {
        self.client = client
    }

    func conversation(of file: File) -> Conversation? { file.conversation.flatMap { try? client.store.conversation($0) } }

    /// Each one is read once: there may be hundreds of files.
    private func origins(of files: [File]) -> [Conversation] {
        var known = Set<String>()
        return files.compactMap(\.conversation).filter { known.insert($0).inserted }.compactMap { try? client.store.conversation($0) }
    }

    /// Those of a conversation that was locked since are not shown any more.
    private func pick(from files: [File], _ query: FileQuery, _ origins: [Conversation]) -> [File] {
        let known = Dictionary(uniqueKeysWithValues: origins.map { ($0.id, $0) })
        func origin(_ file: File) -> Conversation? { file.conversation.flatMap { known[$0] } }
        return query.pick(from: files.filter { origin($0)?.locked != true }) { origin($0)?.agent }
    }

    private func show(_ files: [File]) {
        let origins = origins(of: files)
        (found, self.files, conversations) = (files, pick(from: files, query, origins), origins.filter { !$0.locked })
    }

    func load(_ query: FileQuery) async {
        let isNew = query != self.query
        self.query = query
        if isNew { hasMore = false }
        isLoadingMore = query.needsAll
        defer { if query == self.query { isLoadingMore = false } }
        if isNew || !isLoaded {
            // Something at once: what was there the last time.
            let known = await client.files.remembered()
            guard !Task.isCancelled else { return }
            if !isLoaded || client.isOffline {
                folders = known.folders
                show(known.files)
            } else if case let some = pick(from: found, query, origins(of: found)), !some.isEmpty {
                files = some
            }
        }
        do {
            let (all, page) = try await pages(of: query)
            guard !Task.isCancelled else { return }
            (folders, hasMore, hasFailed, isLoaded) = (page.folders, page.files.count == Self.page, false, true)
            show(all)
            if query.text.isEmpty, query.kind == nil, query.folder == nil {
                await client.files.remember(FilePage(files: Array(all.prefix(Self.page)), folders: page.folders))
            }
        } catch {
            guard !Task.isCancelled else { return }
            (hasFailed, hasMore, isLoaded) = (true, false, true)
        }
    }

    /// The last ones are on the screen.
    func loadMore() async {
        guard hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let asked = query
        guard let (all, page) = try? await pages(of: asked, after: found), asked == query else { return }
        hasMore = page.files.count == Self.page
        show(all)
    }

    /// One more, or as many as it takes to have something to show. With them, the last one.
    private func pages(of query: FileQuery, after known: [File] = []) async throws -> ([File], FilePage) {
        var all = known, ids = Set(known.map(\.id))
        while true {
            let page = try await client.api.filePage(query, before: all.last?.createdAt)
            let new = page.files.filter { ids.insert($0.id).inserted }  // the date of the last one is not always exact: it may come again
            all += new
            if page.files.count < Self.page || new.isEmpty || !query.needsAll && !pick(from: new, query, origins(of: new)).isEmpty { return (all, page) }
        }
    }

    func put(_ files: [String], in folder: String?) async throws {
        try await client.api.put(files, in: folder)
        let page = try? await client.api.filePage()
        if let page {
            folders = page.folders
            await client.files.remember(page)
        }
        show(found.map { file in
            var file = file
            if files.contains(file.id) { file.folder = folder }
            return file
        })
        if self.files.isEmpty { await loadMore() }
    }

    func delete(_ files: [String]) async throws {
        try await client.api.deleteFiles(files)
        let page = try? await client.api.filePage()
        if let page {
            folders = page.folders
            await client.files.remember(page)
        }
        // The copy of a conversation that continues elsewhere takes the place of the one that is gone.
        let known = Set(found.map(\.id)), new = page?.files.filter { !known.contains($0.id) } ?? []
        show((found.filter { !files.contains($0.id) } + new).sorted { $0.createdAt > $1.createdAt })
        if self.files.isEmpty { await loadMore() }
    }
}
