import Observation
import SubaCore
import SwiftUI

/// The files of the server, the latest first, by pages. The first page stays on the iPhone, for when there is no network.
@MainActor @Observable
final class FileList {
    struct Query: Equatable {
        var text = ""
        var kind: File.Kind?
    }

    private(set) var files: [File] = []
    /// The first answer has come, or there is none to wait for.
    private(set) var isLoaded = false
    private(set) var isLoadingMore = false
    /// The last attempt failed.
    private(set) var hasFailed = false
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var query = Query()
    @ObservationIgnored private let client: Client

    /// The server's own.
    private static let page = 40

    init(_ client: Client) {
        self.client = client
    }

    /// Those of a conversation that was locked since are not shown any more.
    private func visible(_ files: [File]) -> [File] {
        files.filter { file in
            guard let conversation = file.conversation else { return true }
            return (try? client.store.conversation(conversation))?.locked != true
        }
    }

    func load(_ query: Query) async {
        if query != self.query || !isLoaded {
            // Something at once: what was there the last time.
            let known = visible(await client.files.remembered())
            guard !Task.isCancelled else { return }
            if !isLoaded || client.isOffline {
                files = known.filter { file in
                    (query.kind == nil || file.kind == query.kind) && (query.text.isEmpty || file.name.localizedStandardContains(query.text))
                }
            }
        }
        self.query = query
        do {
            let found = try await client.api.files(query.text, kind: query.kind)
            guard !Task.isCancelled else { return }
            (files, hasMore, hasFailed, isLoaded) = (visible(found), found.count == Self.page, false, true)
            if query == Query() { await client.files.remember(found) }
        } catch {
            guard !Task.isCancelled else { return }
            (hasFailed, hasMore, isLoaded) = (true, false, true)
        }
    }

    /// The last ones are on the screen.
    func loadMore() async {
        guard hasMore, !isLoadingMore, let last = files.last else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let asked = query
        guard let found = try? await client.api.files(asked.text, kind: asked.kind, before: last.createdAt), asked == query else { return }
        let known = Set(files.map(\.id))  // the date of the last one is not always exact: it may come again
        hasMore = found.count == Self.page
        files += visible(found).filter { !known.contains($0.id) }
    }
}
