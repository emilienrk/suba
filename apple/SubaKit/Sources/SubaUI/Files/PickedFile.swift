import CoreTransferable
import PhotosUI
import SubaCore
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// A file that another part of iOS lends us for an instant, in a folder of its own.
public struct PickedFile: Transferable, Sendable {
    public let url: URL

    private init(taking lent: URL) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: lent.lastPathComponent)
        try FileManager.default.copyItem(at: lent, to: url)  // APFS shares the bytes
    }

    public func discard() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedFile(taking: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedFile(taking: $0.file) }
    }

    /// From the photo library, or from iCloud: `progress` is that of the download.
    public static func load(_ item: PhotosPickerItem, progress: @escaping @Sendable (Double) -> Void) async throws -> PickedFile {
        let observation = Mutex<NSKeyValueObservation?>(nil)
        defer { observation.withLock { $0?.invalidate() } }
        return try await withCheckedThrowingContinuation { continuation in
            let loading = item.loadTransferable(type: PickedFile.self) { result in
                switch result {
                case .success(let file?): continuation.resume(returning: file)
                case .success(nil): continuation.resume(throwing: FileProblem.unreadable)
                // The only way for a photo of the library to fail: it is in iCloud, and there is no network.
                case .failure: continuation.resume(throwing: FileProblem.network)
                }
            }
            let following = loading.observe(\.fractionCompleted) { loading, _ in progress(loading.fractionCompleted) }
            observation.withLock { $0 = following }
        }
    }

    @MainActor public static func load(_ provider: NSItemProvider, _ type: UTType) async throws -> PickedFile {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type) { url, _, error in
                continuation.resume(with: Result {
                    guard let url else { throw error.map { FileProblem($0) } ?? .unreadable }
                    return try PickedFile(taking: url)
                })
            }
        }
    }

    /// A file of another app: iOS downloads it if it has to, and makes a zip of what is a folder, such as some documents.
    @concurrent public static func reading<Value: Sendable>(_ url: URL, _ use: @Sendable (URL) async throws -> Value) async throws -> Value {
        let isOurs = url.startAccessingSecurityScopedResource()
        defer { if isOurs { url.stopAccessingSecurityScopedResource() } }
        var problem: NSError?, copy: Result<PickedFile, any Error> = .failure(FileProblem.gone)
        NSFileCoordinator().coordinate(readingItemAt: url, options: .forUploading, error: &problem) { lent in
            copy = Result { try PickedFile(taking: lent) }
        }
        if let problem { throw FileProblem(problem) }
        let file = try copy.get()
        defer { file.discard() }
        return try await use(file.url)
    }
}
