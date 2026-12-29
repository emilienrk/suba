import Foundation

/// The files that are on this iPhone. What is asked for and is not here is downloaded, and the ones that nobody opened for the
/// longest time leave first.
public actor Files {
    private let api: API
    /// Of what came from the server, or went to it.
    private let folder: URL
    /// What has not left yet is shown from there.
    private let outgoing: URL
    private let limit: Int
    private let transfers: Transfers
    /// Known once it has been counted.
    private var used: Int?
    private var downloads: [String: Task<URL, any Error>] = [:]
    private var previews: [String: Task<URL, any Error>] = [:]
    /// Nothing small can be shown of these: not asked twice.
    private var plain: Set<String> = []

    /// 1 GB, previews included.
    static let limit = 1 << 30
    /// Without a preview on the server, a picture or a document up to this size is downloaded to make one.
    private static let light = 20 << 20

    init(api: API, folder: URL, outgoing: URL, transfers: Transfers, limit: Int = Files.limit) {
        (self.api, self.folder, self.outgoing, self.transfers, self.limit) = (api, folder, outgoing, transfers, limit)
    }

    /// How this file goes, to the server or from it.
    @MainActor public func transfer(_ file: String) -> Transfer { transfers[file] }

    // MARK: Whole files

    /// Where it is on this iPhone, without the network. Null: it has to be downloaded.
    public func local(_ file: File) -> URL? {
        if let url = FilePlace(file.id, in: outgoing).content { return url }
        let place = FilePlace(file.id, in: folder)
        guard let url = place.content else { return nil }
        guard url.fileSize == file.size else {
            remove(place)
            return nil
        }
        touch(place)
        return url
    }

    /// Downloads it unless it is here. Whoever asks for the same file waits for the same download.
    public func whole(_ file: File) async throws -> URL {
        if let url = local(file) { return url }
        if let download = downloads[file.id] { return try await download.value }
        let download = Task {
            do {
                let url = try await self.download(file)
                await transfers.set(file.id, .idle)
                return url
            } catch {
                await transfers.set(file.id, Task.isCancelled ? .idle : .failed(FileProblem(error)))
                throw Task.isCancelled ? CancellationError() : FileProblem(error)
            }
        }
        downloads[file.id] = download
        defer { downloads[file.id] = nil }
        return try await download.value
    }

    /// The user does not want to wait for it any more.
    public func cancel(_ file: String) {
        downloads[file]?.cancel()
    }

    private func download(_ file: File) async throws -> URL {
        await transfers.set(file.id, .waiting)
        let transfer = await transfers[file.id]
        let temporary = try await api.download("/files/\(file.id)") { fraction in
            Task { @MainActor in
                // Nothing after the end.
                switch transfer.state {
                case .waiting, .moving: transfer.state = .moving(fraction)
                default: break
                }
            }
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        // Something in front of our server may answer in its place.
        guard temporary.fileSize == file.size else { throw FileProblem.network }
        let place = FilePlace(file.id, in: folder)
        return try keep(temporary, at: place.content(file.name), in: place)
    }

    // MARK: Previews

    /// A small picture of it: the server's, or one made here. It throws `unreadable` when there is nothing to show, for good.
    public func preview(_ file: File) async throws -> URL {
        for parent in [outgoing, folder] {
            let place = FilePlace(file.id, in: parent)
            guard place.preview.exists else { continue }
            if parent == folder { touch(place) }
            return place.preview
        }
        guard !plain.contains(file.id) else { throw FileProblem.unreadable }
        if let preview = previews[file.id] { return try await preview.value }
        let preview = Task { try await self.findPreview(file) }
        previews[file.id] = preview
        defer { previews[file.id] = nil }
        do {
            return try await preview.value
        } catch {
            if FileProblem(error) == .unreadable { plain.insert(file.id) }
            throw FileProblem(error)
        }
    }

    private func findPreview(_ file: File) async throws -> URL {
        let place = FilePlace(file.id, in: folder)
        do {
            let temporary = try await api.preview(file.id)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard Preparation.isPicture(temporary) else { throw FileProblem.network }
            return try keep(temporary, at: place.preview, in: place)
        } catch let error as APIError where error.code == .notFound {}
        // Those of the agents have none. A video is too big to be downloaded for that.
        let whole: URL
        if let here = local(file) {
            whole = here
        } else if file.size <= Self.light, file.kind == .image || file.mime == "application/pdf" {
            whole = try await self.whole(file)
        } else {
            throw FileProblem.unreadable
        }
        let temporary = URL.temporaryDirectory.appending(path: "\(newID()).jpg")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard await Preparation.preview(of: whole, to: temporary) else { throw FileProblem.unreadable }
        return try keep(temporary, at: place.preview, in: place)
    }

    // MARK: The room it takes

    /// Moved, never written there: a file is whole, or is not here.
    private func keep(_ temporary: URL, at url: URL, in place: FilePlace) throws -> URL {
        try place.make()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temporary, to: url)
        used? += url.fileSize ?? 0
        touch(place)
        trim(except: place)
        return url
    }

    /// Takes over what has just been sent.
    func adopt(_ file: String, from sent: FilePlace) {
        let place = FilePlace(file, in: folder)
        guard sent.content != nil else { return sent.remove() }
        for url in (try? FileManager.default.contentsOfDirectory(at: sent.folder, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix(".part-") {
            try? FileManager.default.removeItem(at: url)
        }
        remove(place)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: sent.folder, to: place.folder)
        used? += Self.size(of: place.folder)
        touch(place)
        trim(except: place)
    }

    public func forget(_ files: [String]) {
        for file in files {
            downloads[file]?.cancel()
            remove(FilePlace(file, in: folder))
        }
        var latest = remembered()
        let count = latest.files.count
        latest.files.removeAll { files.contains($0.id) }
        if latest.files.count < count { remember(latest) }
    }

    private func touch(_ place: FilePlace) {
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: place.folder.path(percentEncoded: false))
    }

    private func remove(_ place: FilePlace) {
        guard place.folder.exists else { return }
        used? -= Self.size(of: place.folder)
        place.remove()
    }

    private func trim(except kept: FilePlace) {
        let places = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        if used == nil { used = places.reduce(0) { $0 + Self.size(of: $1) } }
        guard let used, used > limit else { return }
        let dated = places.map { place in
            (place, (try? place.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for (place, _) in dated.sorted(by: { $0.1 < $1.1 }) where place.lastPathComponent != kept.folder.lastPathComponent {
            if self.used! <= limit { return }
            self.used! -= Self.size(of: place)
            try? FileManager.default.removeItem(at: place)
        }
    }

    private static func size(of place: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ($1.fileSize ?? 0) }
    }
}

// MARK: For an album

extension Files {
    /// A copy on the disk, for `AlbumView`. Without a preview, the whole picture.
    public func picture(_ file: File, isWhole: Bool) async throws -> URL {
        if isWhole { return try await whole(file) }
        do {
            return try await preview(file)
        } catch FileProblem.unreadable {
            return try await whole(file)
        }
    }

    // MARK: The latest ones, for the tab

    private var list: URL { folder.appending(path: ".latest.json") }

    /// To have something to show without a network.
    public func remember(_ latest: FilePage) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(latest).write(to: list, options: .atomic)
    }

    public func remembered() -> FilePage {
        (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode(FilePage.self, from: $0) } ?? FilePage()
    }
}
