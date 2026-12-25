import Foundation

/// Sends the content of the files once the server has their message.
///
/// The server says what it misses of each one. After a cut, the end of the app or a restart, the rest is cut into parts again
/// and given at once to a session that goes on without the app.
actor Uploads {
    private let api: API
    /// Null for an incognito conversation: nothing is written about its files.
    private let store: Store?
    private let library: Files
    private let sender: PartSender
    private let transfers: Transfers
    /// A folder for each file that has not left.
    nonisolated let folder: URL

    /// The app is on the screen.
    private var isOpen = false
    private var isClosed = false
    /// Of an incognito conversation.
    private var accepted: Set<String> = []
    private var patiences: [String: Patience] = [:]
    /// Being looked after, and those to look at once more since something happened meanwhile.
    private var busy: Set<String> = [], again: Set<String> = []
    private var progress: [String: Progress] = [:]
    /// There was no room for all their parts: the next one waits for another to leave.
    private var starving: Set<String> = []
    /// The part that is being written, by file.
    private var cuts: [String: Task<Void, any Error>] = [:]
    private var refusals: [String: Int] = [:]
    /// Their preview is on the server.
    private var shown: Set<String> = []
    private var watcher: Task<Void, Never>?

    private struct Progress {
        let size: Int
        let partSize: Int
        var left: Set<Int>

        func bytes(_ part: Int) -> Int { min(partSize, size - part * partSize) }
    }

    /// A server that is down, while the app is not on the screen: iOS tries again after this.
    private static let later: TimeInterval = 300

    init(api: API, store: Store?, library: Files, transfers: Transfers, folder: URL, configuration: URLSessionConfiguration) {
        (self.api, self.store, self.library, self.transfers, self.folder) = (api, store, library, transfers, folder)
        sender = PartSender(configuration: configuration)
        sweep()
        sender.listen { [weak self] in await self?.ended($0, $1) }
    }

    /// What was put here for a message that was never written.
    private nonisolated func sweep() {
        guard let known = store.flatMap({ try? $0.uploads() }) else { return }
        for place in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !known.contains(place.lastPathComponent) {
            try? FileManager.default.removeItem(at: place)
        }
    }

    // MARK: Before the message

    /// Keeps a copy of the files, until the server has them all.
    nonisolated func keep(_ attachments: [Attachment]) throws {
        do {
            for attachment in attachments { try attachment.copy(to: FilePlace(attachment.id, in: folder)) }
        } catch {
            for attachment in attachments { FilePlace(attachment.id, in: folder).remove() }
            throw FileProblem(error)
        }
    }

    // MARK: The life of the app

    func open() async {
        isOpen = true
        await send()
    }

    /// The session goes on without us.
    func pause() {
        isOpen = false
    }

    /// Nothing touches the folder any more once this returns: another client may take it over.
    func close() async {
        (isOpen, isClosed) = (false, true)
        watcher?.cancel()
        sender.close()
        for patience in patiences.values { Task { await patience.wake() } }
        for cut in cuts.values { _ = await cut.result }
    }

    /// Not in the tests.
    nonisolated var isBackground: Bool { sender.isBackground }

    nonisolated func whenDone(_ action: @escaping @Sendable () -> Void) {
        sender.whenDone(action)
    }

    /// The server took a message, the app opened, or the network is back.
    func send() async {
        for patience in patiences.values { await patience.wake() }
        let files = store.map { (try? $0.acceptedUploads()) ?? [] } ?? Array(accepted)
        await withTaskGroup { group in
            for file in files { group.addTask { await self.follow(file) } }
        }
    }

    /// The server has the message of these, in an incognito conversation.
    func accept(_ files: [String]) async {
        accepted.formUnion(files)
        await send()
    }

    /// The user takes the message back, or the server does not have it any more.
    func forget(_ files: [String]) async {
        for file in files {
            await sender.cancel(file)
            clear(file)
            FilePlace(file, in: folder).remove()
            await transfers.set(file, .idle)
        }
        try? store?.forgetUploads(files)
    }

    private func clear(_ file: String) {
        (progress[file], refusals[file], patiences[file]) = (nil, nil, nil)
        starving.remove(file)
        shown.remove(file)
        accepted.remove(file)
    }

    // MARK: A file

    private func follow(_ file: String) async {
        guard busy.insert(file).inserted else {
            again.insert(file)
            return
        }
        defer { busy.remove(file) }
        let patience = patiences[file] ?? Patience()
        patiences[file] = patience
        while !isClosed {
            await patience.wait()
            again.remove(file)
            do {
                try await advance(file)
                if !again.contains(file) { return }
            } catch let error as APIError where error.code == .notFound {
                return await forget([file])
            } catch {
                let problem = FileProblem(error)
                await transfers.set(file, problem == .network ? .waiting : .failed(problem))
                guard problem == .network, isOpen else { return }
            }
        }
    }

    /// Everything that the server misses is on its way once this returns.
    private func advance(_ file: String) async throws {
        let place = FilePlace(file, in: folder)
        // Before the question: a part that arrives meanwhile is not sent twice.
        let running = await sender.running()
        if !shown.contains(file), let preview = try? Data(contentsOf: place.preview) {
            do {
                try await api.setPreview(file, preview)
            } catch where !error.isPassing {}  // nice to have, no more
            shown.insert(file)
        }
        let state = try await api.parts(file)
        guard !isClosed else { return }
        guard !state.missing.isEmpty, let key = state.key else { return await finish(file) }
        guard let content = place.content, let size = content.fileSize else { throw FileProblem.gone }
        let progress = Progress(size: size, partSize: state.partSize, left: Set(state.missing))
        self.progress[file] = progress
        watch()
        // Their room is needed now: `ended` may come later.
        for part in 0..<state.parts where !progress.left.contains(part) && running[.init(file, part)] == nil {
            try? FileManager.default.removeItem(at: place.part(part))
        }
        var isMoving = running.keys.contains { $0.file == file }
        for part in state.missing where running[.init(file, part)] == nil {
            var url = content
            if state.parts > 1 {
                url = place.part(part)
                let cut = Task { [url] in try await Self.cut(content, from: part * state.partSize, size: progress.bytes(part), into: url) }
                cuts[file] = cut
                defer { cuts[file] = nil }
                do {
                    try await cut.value
                } catch where isMoving && FileProblem(error) == .noRoom {
                    starving.insert(file)
                    return
                }
            }
            guard !isClosed else { return }  // the next launch goes on from there
            // Taken back while it was being cut.
            guard self.progress[file] != nil else { return place.remove() }
            sender.send(.init(file, part), api.uploadRequest(file: file, part: part, key: key), from: url)
            isMoving = true
        }
    }

    /// A megabyte at a time. The part is there whole, or not at all.
    @concurrent static func cut(_ content: URL, from start: Int, size: Int, into url: URL) async throws {
        guard url.fileSize != size else { return }
        let draft = url.appendingPathExtension("new"), files = FileManager.default
        try Data().write(to: draft)
        defer { try? files.removeItem(at: draft) }
        let input = try FileHandle(forReadingFrom: content), output = try FileHandle(forWritingTo: draft)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(start))
        var left = size
        while left > 0 {
            try autoreleasepool {
                guard let bytes = try input.read(upToCount: min(left, 1 << 20)), !bytes.isEmpty else { throw FileProblem.gone }
                try output.write(contentsOf: bytes)
                left -= bytes.count
            }
        }
        try output.close()
        try? files.removeItem(at: url)
        try files.moveItem(at: draft, to: url)
    }

    private func ended(_ part: PartSender.Part, _ result: Result<Void, any Error>) async {
        guard !isClosed else { return }
        let file = part.file, place = FilePlace(file, in: folder)
        switch result {
        case .success:
            try? FileManager.default.removeItem(at: place.part(part.number))
            progress[file]?.left.remove(part.number)
            refusals[file] = nil
            await patiences[file]?.reset()
            // It was the last one, or there is room for another now. When nothing else is on its way, `advance` may be busy with an
            // answer of the server that is older than this part: it has to ask again.
            let isRoom = starving.remove(file) != nil, isLast = await !sender.running().keys.contains { $0.file == file }
            if isRoom || isLast || progress[file]?.left.isEmpty != false { await follow(file) }
        case .failure(let error as URLError) where error.code == .cancelled:
            break  // by us, or by the user who closed the app: `open` looks at what is missing
        case .failure(let error) where error.isPassing:
            if isOpen {
                await follow(file)
            } else if let key = try? store?.uploadKey(file), let url = place.part(part.number).exists ? place.part(part.number) : place.content {
                sender.send(part, api.uploadRequest(file: file, part: part.number, key: key), from: url, notBefore: .now + Self.later)
            }
        case .failure:
            // The key is too old, or the part is not what the server expects: once more from what it says, but not for ever.
            refusals[file, default: 0] += 1
            guard refusals[file]! < 3 else {
                await sender.cancel(file)
                progress[file] = nil
                return await transfers.set(file, .failed(.refused))
            }
            try? FileManager.default.removeItem(at: place.part(part.number))
            await follow(file)
        }
    }

    /// The server has everything. What was sent stays at hand, as if it had been downloaded.
    private func finish(_ file: String) async {
        await library.adopt(file, from: FilePlace(file, in: folder))
        try? store?.forgetUploads([file])
        clear(file)
        await transfers.set(file, .idle)
    }

    // MARK: On the screen

    private func watch() {
        guard isOpen, watcher == nil else { return }
        watcher = Task {
            while !Task.isCancelled, isOpen, !progress.isEmpty {
                let running = await sender.running()
                for file in progress.keys {
                    guard let progress = progress[file], progress.size > 0 else { continue }  // it may be over since
                    let left = progress.left.reduce(0) { $0 + progress.bytes($1) - Int(running[.init(file, $1)] ?? 0) }
                    await transfers.set(file, .moving(min(max(1 - Double(left) / Double(progress.size), 0), 1)))
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            watcher = nil
        }
    }
}
