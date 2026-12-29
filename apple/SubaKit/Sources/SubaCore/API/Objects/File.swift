import Foundation

public struct File: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Word { case image, video, audio, voice, page, document, unknown }

    /// The app's own, but `transcript`.
    public struct Info: Codable, Equatable, Sendable {
        public var width: Double?
        public var height: Double?
        public var seconds: Double?
        /// Between 0 and 1.
        public var waveform: [Double]?
        public var transcript: String?

        public init(width: Double? = nil, height: Double? = nil, seconds: Double? = nil, waveform: [Double]? = nil,
                    transcript: String? = nil) {
            self.width = width
            self.height = height
            self.seconds = seconds
            self.waveform = waveform
            self.transcript = transcript
        }
    }

    public var id: String
    public var kind: Kind
    public var name: String
    public var mime: String
    public var size: Int
    public var info: Info
    public var complete: Bool
    public var createdAt: Date
    /// Null: in none. An older server does not say it.
    public var folder: String?
    /// The user erased its content: only its name is left. An older server does not say it.
    public var deleted: Bool?

    // Only in the list of all the files.
    public var message: String?
    public var conversation: String?
    public var role: Message.Role?
}

extension File {
    public var isDeleted: Bool { deleted == true }

    /// As the server will give it, once it has its message.
    public init(_ file: NewFile, at date: Date) {
        self.init(id: file.id, kind: file.kind, name: file.name, mime: file.mime, size: file.size, info: file.info, complete: false, createdAt: date)
    }
}

/// A page of all the files, the latest first.
public struct FilePage: Codable, Equatable, Sendable {
    /// It exists as long as a file is in it.
    public struct Folder: Codable, Identifiable, Hashable, Sendable {
        public var name: String
        /// How many.
        public var files: Int
        public var id: String { name }

        /// As the server keeps it: single spaces, and 60 characters at most. Null: nothing was typed.
        public static func name(_ typed: String) -> String? {
            var name = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            while name.unicodeScalars.count > 60 || name.last == " " { name.removeLast() }
            return name.isEmpty ? nil : name
        }
    }

    public var files: [File]
    /// All of them, whatever was asked for. Null: this server is too old to have any.
    public var folders: [Folder]?

    public init(files: [File] = [], folders: [Folder]? = nil) {
        (self.files, self.folders) = (files, folders)
    }
}

/// A file as a message announces it, before its content is sent.
public struct NewFile: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int
    public var kind: File.Kind
    public var mime: String
    public var info: File.Info

    public init(id: String = newID(), name: String, size: Int, kind: File.Kind, mime: String, info: File.Info = .init()) {
        self.id = id
        self.name = name
        self.size = size
        self.kind = kind
        self.mime = mime
        self.info = info
    }
}

/// What the server still expects of a file, and how to send it.
public struct Upload: Codable, Equatable, Sendable {
    /// Null in the answer of `GET /files/{id}/parts`.
    public var id: String?
    public var partSize: Int
    public var parts: Int
    public var missing: [Int]
    public var key: String?
}

/// For a conversation, a message or a file.
public func newID() -> String { UUID().uuidString.lowercased() }
