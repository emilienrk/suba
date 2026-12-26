import Foundation

public struct Conversation: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    /// 0 for one that the server does not know yet: its first message waits in the outbox.
    public var rev: Int
    public var agent: String
    // These three are null for its agent's.
    public var backend: String?
    public var model: String?
    public var effort: String?
    public var title: String
    /// `app`, `task`, `webhook:<name>`, or `agent` for a sub-agent.
    public var origin: String
    /// The task that it is a run of, which may be gone.
    public var task: String?
    /// The message that it continues from.
    public var parent: String?
    /// Of a sub-agent: the conversation that gives it its missions. Null for the others.
    public var chief: String?
    /// And the answer that made it there.
    public var launchedBy: String?
    public var pinned: Bool
    public var locked: Bool
    public var archived: Bool
    public var createdAt: Date
    public var activeAt: Date
    /// The position of the last message read.
    public var readThrough: Int
    public var preview: String
    public var unread: Int
    /// Null until the first turn of its CLI ends, and after a `/compact`.
    public var context: Context?

    /// How full the session of its CLI is.
    public struct Context: Codable, Equatable, Sendable {
        public var tokens: Int
        /// Null when the CLI does not say it.
        public var limit: Int?
        /// These numbers are not exact.
        public var estimated: Bool

        public init(tokens: Int, limit: Int?, estimated: Bool = false) {
            (self.tokens, self.limit, self.estimated) = (tokens, limit, estimated)
        }

        /// Between 0 and 1.
        public var share: Double? {
            guard let limit, limit > 0 else { return nil }
            return min(max(Double(tokens) / Double(limit), 0), 1)
        }
    }

    public var choice: Choice {
        get { Choice(agent: agent, backend: backend, model: model, effort: effort) }
        set { (agent, backend, model, effort) = (newValue.agent, newValue.backend, newValue.model, newValue.effort) }
    }

    /// Made by a task or a webhook, not by the user.
    public var isAutomatic: Bool { origin != "app" }

    /// A conversation as this iPhone makes it, before its first message is sent.
    public init(id: String, choice: Choice, title: String, at date: Date) {
        self.id = id
        rev = 0
        agent = choice.agent
        backend = choice.backend
        model = choice.model
        effort = choice.effort
        self.title = title
        origin = "app"
        (pinned, locked, archived) = (false, false, false)
        (createdAt, activeAt) = (date, date)
        readThrough = 0
        preview = title
        unread = 0
    }

    /// Who answers, and with what. Goes with the first message.
    public struct Choice: Codable, Equatable, Sendable {
        public var agent: String
        public var backend: String?
        public var model: String?
        public var effort: String?

        public init(agent: String, backend: String? = nil, model: String? = nil, effort: String? = nil) {
            self.agent = agent
            self.backend = backend
            self.model = model
            self.effort = effort
        }

        /// What the server does with these changes, before it has them.
        public mutating func apply(_ changes: ConversationChanges) {
            if let agent = changes.agent { self = Choice(agent: agent) }  // the rest was chosen for the other agent
            if let backend = changes.backend {
                self.backend = backend
                model = nil  // a model belongs to its CLI
            }
            if let model = changes.model { self.model = model }
            if let effort = changes.effort { self.effort = effort }
        }
    }
}

/// What `PATCH /conversations` changes. Only the fields that are set are sent.
public struct ConversationChanges: Codable, Equatable, Sendable {
    public var title: String?
    public var pinned: Bool?
    public var locked: Bool?
    public var archived: Bool?
    public var agent: String?
    /// These three can go back to the agent's: `.some(nil)`.
    public var backend: String??
    public var model: String??
    public var effort: String??

    public init(
        title: String? = nil, pinned: Bool? = nil, locked: Bool? = nil, archived: Bool? = nil, agent: String? = nil,
        backend: String?? = nil, model: String?? = nil, effort: String?? = nil
    ) {
        self.title = title.map(Self.tidy)
        self.pinned = pinned
        self.locked = locked
        self.archived = archived
        self.agent = agent
        self.backend = backend
        self.model = model
        self.effort = effort
    }

    /// The same title as the server makes of it.
    static func tidy(_ title: String) -> String {
        String(title.tidy.prefix(60))
    }

    /// Written by hand for the last three: null is a value there, and a missing key is not.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned)
        locked = try container.decodeIfPresent(Bool.self, forKey: .locked)
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        func choice(_ key: CodingKeys) throws -> String?? {
            container.contains(key) ? .some(try container.decodeIfPresent(String.self, forKey: key)) : nil
        }
        backend = try choice(.backend)
        model = try choice(.model)
        effort = try choice(.effort)
    }
}

extension String {
    /// On one line, without a space too many.
    var tidy: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

extension Conversation {
    /// What the server does with these changes, before it has them.
    mutating func apply(_ changes: ConversationChanges) {
        if let title = changes.title, !title.isEmpty { self.title = title }
        if let pinned = changes.pinned { self.pinned = pinned }
        if let locked = changes.locked { self.locked = locked }
        if let archived = changes.archived { self.archived = archived }
        choice.apply(changes)
    }
}
