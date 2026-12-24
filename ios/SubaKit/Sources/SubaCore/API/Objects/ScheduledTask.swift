import Foundation

public struct ScheduledTask: Codable, Identifiable, Equatable, Sendable {
    public struct Run: Codable, Equatable, Sendable {
        public enum Result: String, Word { case running, succeeded, failed, stopped, interrupted, unknown }

        public var startedAt: Date?
        public var backend: String?
        public var result: Result?
        /// Null when it had nothing to say.
        public var message: String?
    }

    /// Each run in a conversation of its own, or all in one: without any memory of the others, or with it.
    public enum Runs: String, Word { case apart, together, following, unknown }

    public var id: String
    public var rev: Int
    /// Null: the default one.
    public var agent: String?
    /// Where its answers go. The latest one, when it `hasRuns`.
    public var conversation: String?
    public var name: String
    /// Five fields of cron, or a date.
    public var schedule: String
    public var prompt: String
    /// Run instead of waking an agent with `prompt`.
    public var command: String
    /// Null: paused.
    public var nextRun: Date?
    public var once: Bool
    public var rings: Bool
    public var builtin: Bool
    /// Null: the server is older than this choice, and they all share one conversation.
    public var runs: Runs?
    /// Empty before the first run.
    public var last: Run

    /// Each run has a conversation of its own: those whose `task` is this one.
    public var hasRuns: Bool { runs == .apart && !once }
}

/// What `PATCH /tasks/{id}` takes. Only the fields that are set are sent.
public struct TaskChanges: Encodable, Equatable, Sendable {
    public var name: String?
    public var schedule: String?
    public var prompt: String?
    public var command: String?
    /// `.some(nil)` for the default one.
    public var agent: String??
    public var ring: Bool?
    public var runs: ScheduledTask.Runs?
    public var paused: Bool?

    public init() {}
}
