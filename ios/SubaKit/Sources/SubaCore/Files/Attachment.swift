import Foundation

/// A file that is ready to leave: what its message announces, and where it is until the message is sent.
public struct Attachment: Identifiable, Equatable, Sendable {
    public var file: NewFile
    public var url: URL
    /// A JPEG, of 1 MB at most.
    public var preview: URL?

    public init(file: NewFile, url: URL, preview: URL? = nil) {
        self.file = file
        self.url = url
        self.preview = preview
    }

    public var id: String { file.id }

    /// Puts it in `place`, without a second copy on the disk.
    func copy(to place: FilePlace) throws {
        place.remove()
        try place.make()
        try FileManager.default.copyItem(at: url, to: place.content(file.name))
        if let preview { try FileManager.default.copyItem(at: preview, to: place.preview) }
    }
}

/// Why a file cannot be prepared, sent or opened. The app has its own words for each one.
public enum FileProblem: Error, Equatable, Sendable {
    /// There is no room left on this iPhone.
    case noRoom
    /// It is not here any more, or not on the server.
    case gone
    /// It is not what its name says.
    case unreadable
    /// The server does not take it, whatever is tried.
    case refused
    /// The network, or the server. Another attempt may pass.
    case network

    public init(_ error: any Error) {
        let cocoa = error as? CocoaError
        self = switch error {
        case let problem as FileProblem: problem
        case _ where cocoa?.code == .fileWriteOutOfSpace, POSIXError.ENOSPC: .noRoom
        case _ where cocoa?.code == .fileNoSuchFile || cocoa?.code == .fileReadNoSuchFile: .gone
        case let error as URLError where error.code == .cannotWriteToFile: .noRoom
        case let error as APIError where error.code == .notFound: .gone
        case let error as APIError where !error.isPassing: .refused
        case is URLError, is APIError: .network
        default: .unreadable
        }
    }
}
