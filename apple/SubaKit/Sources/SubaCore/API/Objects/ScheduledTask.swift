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
    /// Cron, a date or `@ondemand`.
    public var schedule: String
    public var prompt: String
    /// Run instead of waking an agent with `prompt`.
    public var command: String
    /// A reminder, sent as it is instead of waking an agent. Null: the server is older, like for the next two.
    public var text: String?
    /// With `once`: it has a conversation of its own, instead of answering where it was asked for.
    public var own: Bool?
    /// With `once`: it ran, and the user is not done with it.
    public var over: Bool?
    /// When the user was done with it. It is not `over` any more, and goes after a while.
    public var doneAt: Date?
    /// Null: on demand, paused, over or done.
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
    public var isOnDemand: Bool { schedule == Schedule.onDemand.text }
    public var isReminder: Bool { text?.isEmpty == false }
    public var isOver: Bool { over == true }
}

extension [ScheduledTask] {
    /// Those with a date that ran and that the user is not done with, the latest first.
    public var over: [ScheduledTask] {
        filter(\.isOver).sorted { ($0.last.startedAt ?? .distantPast) > ($1.last.startedAt ?? .distantPast) }
    }

    /// Those with a date that did not come, the soonest first, and the paused ones at the end.
    public var upcoming: [ScheduledTask] {
        filter { $0.once && !$0.isOver && $0.doneAt == nil }.sorted { ($0.nextRun ?? .distantFuture) < ($1.nextRun ?? .distantFuture) }
    }

    /// Those that the user was done with, the latest first.
    public var done: [ScheduledTask] {
        filter { $0.doneAt != nil }.sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
    }

    /// Those that repeat, including on demand. The server's own come last.
    public var recurring: [ScheduledTask] { filter { !$0.once && !$0.builtin } + filter { !$0.once && $0.builtin } }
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
    public var own: Bool?
    public var paused: Bool?

    public init() {}
}
