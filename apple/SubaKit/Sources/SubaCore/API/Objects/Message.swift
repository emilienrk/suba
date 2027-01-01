import Foundation

/// A message of a conversation, with the names of `docs/api.md`.
public struct Message: Codable, Identifiable, Equatable, Sendable {
    public enum Role: String, Word { case user, agent, unknown }
    public enum Kind: String, Word { case chat, event, task, webhook, copy, unknown }
    public enum Status: String, Word { case waiting, queued, running, done, stopped, failed, interrupted, unknown }
    public enum Failure: String, Word { case quota, login, timeout, other, unknown }

    public var id: String
    public var rev = 0
    public var conversation = ""
    /// Only goes up: the running answer moves after the messages that join it.
    public var position: Int
    public var role: Role
    public var kind = Kind.chat
    public var status: Status
    public var text: String
    /// The memory of the agent starts here: it knows nothing of what is above. Null: the server is older than that.
    public var fresh: Bool?
    public var createdAt = Date.distantPast
    public var files: [File] = []
    public var blocks: [Block] = []

    // Of the user
    /// A text or a link from another app: not the user's words.
    public var shared: String?
    /// The answer to this message.
    public var turn: String?
    /// The conversation whose agent wrote it. Null: the user did.
    public var sender: String?
    /// It waits for the end of the answer being written. Null: the server is older than that.
    public var held: Bool?
    /// What a neutral agent begins with. Its text stays on the server, and it is never shown. Null: the server is older than that.
    public var opening: Bool?

    // Of an agent
    public var backend: String?
    public var model: String?
    public var startedAt: Date?
    public var endedAt: Date?
    public var actions: Int?
    public var failure: Failure?
    /// What the CLI said.
    public var error: String?
    /// `new_session` or `fallback`.
    public var notice: String?
    /// When a turn that its quota stopped runs again by itself.
    public var retryAt: Date?

    public init(id: String, position: Int, role: Role, status: Status = .done, text: String) {
        self.id = id
        self.position = position
        self.role = role
        self.status = status
        self.text = text
    }

    /// What a sub-agent did, told to its chief. Never shown: the sub-agent is.
    public var isReport: Bool { sender != nil && kind == .event }

    /// It has no place in the list.
    public var isHidden: Bool { isReport || opening == true }

    /// No agent has had it: the user can still take it back.
    public var isUntouched: Bool {
        role == .user && sender == nil && turn == nil && [.waiting, .queued, .stopped].contains(status)
    }

    /// How long the work took.
    public var duration: TimeInterval? {
        guard let startedAt, let endedAt else { return nil }
        return max(0, endedAt.timeIntervalSince(startedAt))
    }
}

/// What an agent did or said on the way to its answer.
public struct Step: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Word { case text, shell, read, edit, web, agent, skill, tool, unknown }

    public var n: Int
    public var kind: Kind
    /// One line, such as `df -h /mnt/backup`.
    public var label: String
    /// The whole command or text, when it is longer than the label.
    public var detail: String
    /// Null while it runs.
    public var ok: Bool?
    public var startedAt: Date
    public var endedAt: Date?

    public var id: Int { n }
}
