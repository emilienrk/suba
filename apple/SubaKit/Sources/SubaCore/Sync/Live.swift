import Foundation
import Observation

/// What is never written on the iPhone: the answers being written, and the incognito conversations.
@MainActor @Observable
public final class Live {
    /// The work of a running answer.
    public struct Work: Equatable, Sendable {
        /// What the agent did and said, in order.
        public fileprivate(set) var steps: [Step] = []
        /// What it is writing: its answer, unless it goes on with something else.
        public fileprivate(set) var text = ""
        /// Its place among the steps.
        fileprivate var place = 0

        public var actions: Int { steps.count { $0.kind != .text } }
        /// The last thing that the agent said before it went on working, as Markdown.
        public var said: String? { steps.last { $0.kind == .text }.map { $0.detail.isEmpty ? $0.label : $0.detail } }
    }

    public struct Room: Equatable, Sendable {
        public fileprivate(set) var conversation: Conversation
        /// By position.
        public fileprivate(set) var messages: [Message]
    }

    /// By message.
    public private(set) var works: [String: Work] = [:]
    /// The incognito conversations, by id.
    public private(set) var rooms: [String: Room] = [:]

    public init() {}

    struct Event: Decodable, Sendable {
        var message: String
        var step: Int?
        var add: String?
        var text: String?
        var action: Step?
        /// The whole state, for an app that has just arrived.
        var steps: [Step]?
    }

    /// An event of the stream, as JSON.
    package func apply(event data: Data) {
        if let event = try? Wire.decode(Event.self, from: data) { apply(event) }
    }

    func apply(_ event: Event) {
        var work = event.steps == nil ? works[event.message] ?? Work() : Work()
        if let steps = event.steps { work.steps = steps }
        if let action = event.action {
            // What was being written before an action was not the answer: it becomes a step too.
            if action.n > work.place, work.place > 0 { work.fold() }
            if let index = work.steps.firstIndex(where: { $0.n == action.n }) {
                work.steps[index] = action
            } else {
                work.steps.append(action)
            }
        } else if let step = event.step {
            if step > work.place {
                work.fold()
                work.place = step
            }
            // An older place is only ever emptied, when the turn starts again: the steps had it already.
            if step == work.place { work.text = event.text ?? work.text + (event.add ?? "") }
        }
        works[event.message] = work
    }

    /// These answers are over: the database has their text.
    package func settle(_ messages: Set<String>) {
        for message in messages where works[message] != nil { works[message] = nil }
    }

    struct IncognitoChange: Decodable, Sendable {
        struct Deleted: Decodable, Sendable {
            var kind: String
            var id: String
        }

        var deleted: [Deleted]?
        var conversations: [Conversation]?
        var messages: [Message]?
    }

    func apply(_ change: IncognitoChange) {
        for deleted in change.deleted ?? [] {
            if deleted.kind == "conversation" { rooms[deleted.id] = nil }
            guard deleted.kind == "message" else { continue }
            for id in rooms.keys { rooms[id]?.messages.removeAll { $0.id == deleted.id } }
        }
        for conversation in change.conversations ?? [] {
            rooms[conversation.id, default: Room(conversation: conversation, messages: [])].conversation = conversation
        }
        for message in change.messages ?? [] {
            guard var room = rooms[message.conversation] else { continue }
            room.messages.removeAll { $0.id == message.id }
            let index = room.messages.firstIndex { $0.position > message.position } ?? room.messages.endIndex
            room.messages.insert(message, at: index)
            rooms[message.conversation] = room
            if message.status != .running { works[message.id] = nil }
        }
    }

    /// The server closed it while nobody listened.
    func forget(room: String) {
        rooms[room] = nil
    }
}

extension Live.Work {
    fileprivate mutating func fold() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines), line = words.tidy
        if !words.isEmpty {
            let label = line.count <= 80 ? line : line.prefix(79) + "…"
            steps.append(Step(n: place, kind: .text, label: label, detail: label == words ? "" : words, ok: nil, startedAt: .now, endedAt: .now))
        }
        text = ""
    }
}
