import Foundation

/// What the app and its extensions give each other. The database is not here: iOS kills a suspended app that holds a lock on a
/// shared file.
///
/// - `snapshot.json`: written by the app, read by the extensions.
/// - `quotas.json`: written by the app and by the widgets, read by the widgets.
/// - `inbox/`: written by the share extension, emptied by the app.
/// - `glance.json`: written by the widget, for when it has no connection. See `Glance.Reading`.
/// - `choices`: what the user chose in the settings, when an extension needs it too.
public struct SharedFolder: Sendable {
    public let url: URL

    public init(_ url: URL) {
        self.url = url
    }

    static let groupName = Bundle.main.object(forInfoDictionaryKey: "SubaAppGroup") as? String

    /// The group is in the Info.plist of each target. Null without the right to it.
    public static let group: SharedFolder? = {
        guard let group = groupName else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group).map(SharedFolder.init)
    }()

    // MARK: Choices

    public static var choices: UserDefaults { groupName.flatMap { UserDefaults(suiteName: $0) } ?? .standard }

    /// Photos and videos leave as they are, instead of lighter.
    public static let originalPhotos = "originalPhotos"
    public static var sendsOriginals: Bool { choices.bool(forKey: originalPhotos) }

    // MARK: Snapshot

    /// The agents, and the latest conversations without the locked ones.
    public struct Snapshot: Codable, Equatable, Sendable {
        public struct Agent: Codable, Identifiable, Equatable, Sendable {
            public var id: String
            public var name: String
            public var description: String
            public var avatar: SubaCore.Agent.Avatar
            /// Null: an older version of the app wrote this.
            public var backend: String?
        }

        public struct Conversation: Codable, Identifiable, Equatable, Sendable {
            public var id: String
            public var title: String
            public var agent: String
        }

        /// The first one is the default agent.
        public var agents: [Agent]
        public var conversations: [Conversation]
    }

    private var snapshotFile: URL { url.appending(path: "snapshot.json") }

    public func snapshot() -> Snapshot? {
        (try? Data(contentsOf: snapshotFile)).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
    }

    func write(_ snapshot: Snapshot) throws {
        try JSONEncoder().encode(snapshot).write(to: snapshotFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Quotas

    private var quotasFile: URL { url.appending(path: "quotas.json") }

    func quotas(of device: String) -> Quotas? {
        (try? Data(contentsOf: quotasFile)).flatMap { try? JSONDecoder().decode(Quotas.self, from: $0) }.flatMap { $0.device == device ? $0 : nil }
    }

    func write(_ quotas: Quotas) throws {
        try JSONEncoder().encode(quotas).write(to: quotasFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func forgetQuotas() { try? FileManager.default.removeItem(at: quotasFile) }

    // MARK: Inbox

    /// A message that an extension sent, or tried to. The app sends it again: the server receives it once.
    public struct Item: Codable, Equatable, Sendable {
        public var conversation: String
        public var message: OutgoingMessage
        public var createdAt: Date

        public init(conversation: String, message: OutgoingMessage, createdAt: Date = .now) {
            self.conversation = conversation
            self.message = message
            self.createdAt = createdAt
        }
    }

    private var inbox: URL { url.appending(path: "inbox", directoryHint: .isDirectory) }

    public func add(_ item: Item) throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try JSONEncoder().encode(item).write(to: inbox.appending(path: "\(item.message.id).json"),
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Gives each item to `keep`, the oldest first, and forgets it once it is kept.
    func empty(_ keep: (Item) throws -> Void) {
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        let items = files.compactMap { file in
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) }.map { (file, $0) }
        }
        for (file, item) in items.sorted(by: { $0.1.createdAt < $1.1.createdAt }) where (try? keep(item)) != nil {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The device is not paired any more.
    public func erase() {
        try? FileManager.default.removeItem(at: snapshotFile)
        forgetGlance()
        try? FileManager.default.removeItem(at: inbox)
        forgetQuotas()
    }
}
