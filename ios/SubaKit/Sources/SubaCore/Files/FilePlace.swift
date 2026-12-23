import Foundation

/// The folder of a file on this iPhone: its content, under its own name since iOS shows it, and what the app makes around it.
struct FilePlace: Equatable, Sendable {
    let folder: URL

    /// `id` may come from the server: it is never more than a name.
    init(_ id: String, in parent: URL) {
        folder = parent.appending(path: Self.tidy(id), directoryHint: .isDirectory)
    }

    func content(_ name: String) -> URL { folder.appending(path: Self.tidy(name)) }

    /// The only file there whose name does not begin with a dot.
    var content: URL? {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? []
        return files.first
    }

    var preview: URL { folder.appending(path: ".preview.jpg") }

    func part(_ number: Int) -> URL { folder.appending(path: ".part-\(number)") }

    func make() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Without a second copy on the disk: APFS shares the bytes.
    func copy(to other: FilePlace) throws {
        other.remove()
        try FileManager.default.createDirectory(at: other.folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder, to: other.folder)
    }

    /// Never a path nor a hidden file, and short enough for the disk.
    static func tidy(_ name: String) -> String {
        let name = String(name.map { $0 == "/" || $0 == ":" || $0.isNewline || $0 == "\0" ? "_" : $0 })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
        var (stem, end) = (Substring(name), Substring())
        if let dot = name.lastIndex(of: "."), name.distance(from: dot, to: name.endIndex) <= 13 { (stem, end) = (name[..<dot], name[dot...]) }
        while stem.utf8.count + end.utf8.count > 200 { stem.removeLast() }
        return stem.isEmpty ? "file" : String(stem + end)
    }
}

extension URL {
    var fileSize: Int? {
        var url = self
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    var exists: Bool { FileManager.default.fileExists(atPath: path(percentEncoded: false)) }
}
