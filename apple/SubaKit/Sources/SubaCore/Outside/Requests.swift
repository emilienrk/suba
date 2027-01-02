import Foundation

/// Why a shortcut gets no text. It ends there: a guess, or half an answer, would pass for what was asked for.
public enum NoAnswer: Error, Equatable, Sendable {
    /// No connection: the message waits in the outbox, and iOS sends it later.
    case notSent
    /// The server does not want the message.
    case refused
    /// The agent waits for the user.
    case asks
    case works
    /// Stopped, or failed.
    case over(Message)
    /// Nobody has answered yet, or only without words.
    case nothing, wordless
    case locked, gone
}

/// What a shortcut asks of the agents, and the text that it gets back. There is no screen, and the answer may take an hour.
@MainActor
public final class Requests {
    public enum Source: Equatable, Sendable {
        case agent(String), conversation(String), task(String)
    }

    private let client: Client
    private let replies: Replies
    private let patience: Duration
    private var store: Store { client.store }

    /// `patience` is for a message to leave: longer than for a button, since a car that comes out of a garage takes a moment to find the network.
    public init(_ client: Client, _ replies: Replies, patience: Duration = .seconds(60)) {
        (self.client, self.replies, self.patience) = (client, replies, patience)
    }

    /// Sends a message, and returns the text of its answer. Null when nobody waits for it. Called again with the same one, it does
    /// not send it again. Without an agent, the conversation has to be there already.
    public func ask(_ message: OutgoingMessage, with attachments: [Attachment] = [], in conversation: String, waits: Bool) async throws -> String? {
        let id = message.id, isNew = try store.position(of: id) == nil && store.fate(of: id) == .sent
        if message.agent == nil {
            let isConnected = try await client.catchUp()
            let last = try await messages(of: conversation, isConnected).last { $0.role == .agent }
            if isNew { try checkAlone(last) }  // or the server would take this for what the user answers
        }
        defer { client.awaited[id] = nil }
        if waits { try hush(conversation, for: id) }
        if isNew { try client.send(message, with: attachments, to: conversation, isTyped: false) }
        let hasLeft = await store.reaches(waits ? patience : Replies.patience) { $0.fate(of: id) != .waiting(id) }
        if store.fate(of: id) == .refused(id) { throw NoAnswer.refused }
        guard waits else { return nil }  // without a network, iOS sends it later
        guard hasLeft else { throw NoAnswer.notSent }
        return try await deliver(following { store in
            // The user took it back, or deleted its conversation.
            guard let asked = try store.messages([id]).first else { throw NoAnswer.gone }
            guard let answer = try asked.turn.flatMap({ try store.messages([$0]).first }) else {
                if asked.status == .stopped { throw NoAnswer.over(asked) }
                try checkAlone(store.turn(conversation).answer)  // the one before it
                return nil
            }
            client.awaited[id] = conversation
            return try over(answer)
        })
    }

    /// The last one that is over, from the server, or else from this iPhone. It stays unread: a shortcut may look at it every hour
    /// without showing it to anyone.
    public func lastAnswer(of source: Source) async throws -> String {
        let isConnected = try await client.catchUp()
        switch source {
        case .agent(let agent):
            var last: Message?
            for conversation in try store.latest(of: agent) {
                // Nothing in those that follow is later.
                if let end = last?.endedAt, end >= conversation.activeAt { break }
                // Without a model, it is a script or a reminder.
                let answers = try await messages(of: conversation.id, isConnected).filter { $0.isAnswer && $0.backend?.isEmpty == false }
                last = ([last].compactMap(\.self) + answers).max { $0.endedAt ?? .distantPast < $1.endedAt ?? .distantPast }
            }
            return try text(of: last)
        case .conversation(let conversation): return try text(of: await messages(of: conversation, isConnected).last(where: \.isAnswer))
        case .task(let id):
            guard let task = try store.task(id) else { throw NoAnswer.gone }
            // The one before would pass for this one.
            if task.last.result == .running { throw NoAnswer.works }
            return try text(of: await answer(of: task, isConnected))
        }
    }

    /// Returns what the run wrote. Null when it had nothing to say, or when nobody waits for it. A task that is already at work does
    /// not start again: its present run is the one.
    public func run(_ id: String, waits: Bool) async throws -> String? {
        try await client.catchUp()
        guard let task = try store.task(id) else { throw NoAnswer.gone }
        if waits, try store.isLocked(task) { throw NoAnswer.locked }
        let before = task.last
        var isJoined = false
        /// A run that could not even begin has no date of its own. But the end of the one before is not ours.
        @Sendable func isNext(_ run: ScheduledTask.Run) -> Bool { before.result == .running ? run.startedAt != before.startedAt : run != before }
        do {
            try await client.api.runTask(id)
        } catch let error as APIError where error.code == .conflict {
            isJoined = before.result == .running
        } catch let error as APIError where error.code == .notFound {
            throw NoAnswer.gone
        } catch where error.isPassing {
            // The server may have heard it. It is not told twice: the task would do everything twice.
            guard await store.reaches(Replies.patience, { (try? $0.task(id))?.map { isNext($0.last) } == true }) else { throw error }
        }
        guard waits else { return nil }
        let request = newID()
        defer { client.awaited[request] = nil }
        let done: ScheduledTask? = try await following { store in
            // One with a date goes away when it had nothing to say.
            guard let task = try store.task(id) else { return .some(nil) }
            let isOurs = isJoined || isNext(task.last)
            if isOurs, task.last.result != .running { return task }
            if isOurs, let answer = try task.last.message.flatMap({ try store.messages([$0]).first }) {
                client.awaited[request] = task.conversation
                try checkAlone(answer)
            } else if !task.hasRuns, let conversation = task.conversation {
                try hush(conversation, for: request)
            }
            return nil
        }
        guard let done, let answer = try await answer(of: done, true) else { return nil }
        return try await deliver(answer)
    }

    /// Of the last run of a task. Null when it had nothing to say.
    private func answer(of task: ScheduledTask, _ isConnected: Bool) async throws -> Message? {
        guard let id = task.last.message, let conversation = task.conversation else {
            guard let result = task.last.result, result != .succeeded else { return nil }
            // A script that was stopped leaves no message.
            throw NoAnswer.over(Message(id: "", position: 0, role: .agent, status: .init(rawValue: result.rawValue) ?? .unknown, text: ""))
        }
        return try await messages(of: conversation, isConnected).first { $0.id == id }.flatMap(over)
    }

    /// The last ones, from the server, or else from this iPhone.
    private func messages(of conversation: String, _ isConnected: Bool) async throws -> [Message] {
        struct Page: Decodable { var messages: [Message] }
        try checkOpen(conversation)
        do {
            guard isConnected else { throw URLError(.notConnectedToInternet) }
            return try Wire.decode(Page.self, from: await client.api.messages(conversation)).messages
        } catch let error as APIError where error.code == .notFound {
            throw NoAnswer.gone
        } catch where error.isPassing {
            return try store.messages(store.thread(conversation).messages.map(\.id))
        }
    }

    /// Nothing rings about this conversation: see `Client.awaited`. Not while something else is at work there, which the user has to hear of.
    private func hush(_ conversation: String, for request: String) throws {
        client.awaited[request] = try store.turn(conversation).isAtWork ? nil : conversation
    }

    /// Null while it is being written.
    private func over(_ answer: Message) throws -> Message? {
        try checkAlone(answer)
        guard !answer.isUnderWay else { return nil }
        guard answer.status == .done else { throw NoAnswer.over(answer) }
        return answer
    }

    /// An agent that works without the user.
    private func checkAlone(_ answer: Message?) throws {
        if let answer, answer.isUnderWay, answer.isAsking { throw NoAnswer.asks }
    }

    private func checkOpen(_ conversation: String) throws {
        guard let found = try store.conversation(conversation) else { throw NoAnswer.gone }
        if found.locked { throw NoAnswer.locked }
    }

    /// For as long as iOS allows, whatever becomes of the network.
    private func following<Value>(_ find: (Store) throws -> Value?) async throws -> Value {
        for await _ in store.changes() {
            if let found = try find(store) { return found }
        }
        throw CancellationError()
    }

    /// The text has someone to hear it: the conversation is read, so nothing rings about it once `awaited` is over. Unless another answer is
    /// unread there: reading goes up to a message, and that one would count as read too.
    private func deliver(_ answer: Message) async throws -> String {
        let text = try text(of: answer)
        if try store.conversation(answer.conversation)?.unread ?? 0 <= 1 { await replies.markRead(answer.id, in: answer.conversation) }
        try checkOpen(answer.conversation)
        return text
    }

    private func text(of answer: Message?) throws -> String {
        guard let answer else { throw NoAnswer.nothing }
        try checkOpen(answer.conversation)  // it may have been locked while the agent wrote
        let text = SpokenText.whole(answer.words)
        guard !text.isEmpty else { throw NoAnswer.wordless }
        return text
    }
}

extension Message {
    fileprivate var isAnswer: Bool { role == .agent && status == .done }
}

extension Store {
    /// The conversations where the last answer of an agent may be, the latest first. Not those that are locked or put away.
    func latest(of agent: String) throws -> [Conversation] {
        try conversations(.agent(agent)).map(\.conversation).filter { !$0.locked }.sorted { $0.activeAt > $1.activeAt }
    }
}
