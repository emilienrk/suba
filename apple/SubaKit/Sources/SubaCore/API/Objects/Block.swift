import Foundation

/// A part of a message that the user can act on. `text` says the same in words, for a type that this version does not know.
public struct Block: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var type: String
    public var data: JSON
    /// What the user did.
    public var state: JSON
    /// Closed, it stays visible with its answer and without its buttons.
    public var open: Bool
    public var text: String

    public enum Content: Equatable, Sendable {
        case checklist(Checklist)
        case buttons(Buttons)
        case form(Form)
        case album(Album)
        case chart(Chart)
        case secret(Secret)
        case question(Question)
        case phone(PhoneRequest)
        case approval(Approval)
        case reminder(Reminder)
        case unknown
    }

    public struct Checklist: Codable, Equatable, Sendable {
        public var title: String
        public var items: [String]
    }

    public struct Buttons: Codable, Equatable, Sendable {
        public var options: [String]
    }

    public struct Form: Codable, Equatable, Sendable {
        public struct Field: Codable, Identifiable, Equatable, Sendable {
            public enum Kind: String, Word {
                case text, number, date, time, choice, choices, toggle, unknown
                case longText = "long_text"
            }

            public var id: String
            public var label: String
            public var type: Kind
            public var options: [String]
            public var required: Bool
            /// What it holds at first.
            public var value: JSON?
        }

        public var title: String
        /// The words of its button. Empty for the app's own.
        public var submit: String
        public var fields: [Field]
    }

    public struct Album: Codable, Equatable, Sendable {
        /// Ids of the message's files.
        public var files: [String]
        public var caption: String
    }

    public struct Chart: Codable, Equatable, Sendable {
        public enum Kind: String, Word { case bar, line, area, point, pie, unknown }

        public struct Series: Codable, Equatable, Sendable {
            public var name: String
            public var values: [Double?]

            public init(name: String, values: [Double?]) { (self.name, self.values) = (name, values) }
        }

        public var kind: Kind
        public var title: String
        public var unit: String
        public var x: [String]
        public var series: [Series]

        public init(kind: Kind, title: String, unit: String, x: [String], series: [Series]) {
            (self.kind, self.title, self.unit, self.x, self.series) = (kind, title, unit, x, series)
        }
    }

    public struct Secret: Codable, Equatable, Sendable {
        public var kind: SecretKind?
        public var name: String
        public var why: String
    }

    public struct Question: Codable, Equatable, Sendable {
        public var question: String
        public var options: [String]
    }

    public struct PhoneRequest: Codable, Equatable, Sendable {
        public enum Action: String, Word {
            case location, unknown
            case changeReminder = "change_reminder", completeReminder = "complete_reminder", deleteReminder = "delete_reminder"
            case addReminder = "add_reminder", listReminders = "list_reminders", addEvent = "add_event", listEvents = "list_events"
        }

        public var action: Action
        public var title: String
        public var notes: String
        public var list: String
        public var start: String
        public var end: String
        public var place: String
        // Null in what was asked before the server had them.
        /// A `Repetition`, or `none` to stop it.
        public var `repeat`: String?
        /// Of a reminder that is already there. `title` is then the one that it must have.
        public var id: String?
        public var newTitle: String?
    }

    /// What an agent wants to do to Suba itself. The server wrote all of it from what is true, but `why`.
    public struct Approval: Codable, Equatable, Sendable {
        public enum Action: String, Word {
            case write, open, stop, resume, update, unknown
            case deleteConversations = "delete_conversations", deleteSecret = "delete_secret", changeSettings = "change_settings"
            case createAgent = "create_agent", changeAgent = "change_agent", deleteAgent = "delete_agent"
            case changeMemory = "change_memory", undoMemory = "undo_memory"
            case addServer = "add_mcp_server", removeServer = "remove_mcp_server"
        }

        public struct Change: Codable, Equatable, Sendable {
            public var field: String
            /// Null for what was not there.
            public var before: JSON?
            /// Null for what goes.
            public var after: JSON?
        }

        public struct Subject: Codable, Identifiable, Equatable, Sendable {
            public var id: String
            public var title: String
            public var messages: Int
            public var activeAt: Date
        }

        public var action: Action
        /// Of what it is about.
        public var name: String
        public var changes: [Change]
        /// Those that go.
        public var conversations: [Subject]
        /// Something is lost for good.
        public var deletes: Bool
        /// In the words of the agent.
        public var why: String
    }

    /// Nobody answers it: the user talks about it if they want to. Its text is also that of its message.
    public struct Reminder: Codable, Equatable, Sendable {
        public var title: String
        public var text: String
        /// When it was due.
        public var at: Date
    }

    /// Its data, typed. Decoded at each call: a view keeps the result.
    public var content: Content {
        func decoded<Data: Decodable>(_ make: (Data) -> Content) -> Content {
            guard let json = try? Wire.encode(data), let data = try? Wire.decode(Data.self, from: json) else { return .unknown }
            return make(data)
        }
        return switch type {
        case "checklist": decoded(Content.checklist)
        case "buttons": decoded(Content.buttons)
        case "form": decoded(Content.form)
        case "album": decoded(Content.album)
        case "chart": decoded(Content.chart)
        case "secret": decoded(Content.secret)
        case "question": decoded(Content.question)
        case "phone": decoded(Content.phone)
        case "approval": decoded(Content.approval)
        case "reminder": decoded(Content.reminder)
        default: .unknown
        }
    }

    /// What the user answered, or checked.
    public var answer: BlockAnswer? { BlockAnswer(state: state) }

    /// The same block once this answer is given, before the server says so.
    public func answered(_ answer: BlockAnswer) -> Block {
        var block = self
        block.state = answer.state
        if type != "checklist" { block.open = false }
        return block
    }
}

/// What `POST /blocks/{id}` takes, which is also what the state of the block then says.
public enum BlockAnswer: Equatable, Sendable {
    /// The numbers of the items that are done.
    case done([Int])
    case option(Int)
    case text(String)
    case values([String: JSON])
    /// Its value never goes to the disk: only `API.answer` takes it, never the outbox.
    case secret(String)
    case result([String: JSON])
    /// Never kept to leave later, like the next one: only `API.answer` takes them, while the agent waits.
    case approved
    case refused
    case error(String)

    var body: JSON {
        switch self {
        case .done(let items): ["done": .array(items.map { .number(Double($0)) })]
        case .option(let option): ["option": .number(Double(option))]
        case .text(let text): ["text": .string(text)]
        case .values(let values): ["values": .object(values)]
        case .secret(let value): ["value": .string(value)]
        case .result(let result): ["result": .object(result)]
        case .approved: ["approved": true]
        case .refused: ["refused": true]
        case .error(let error): ["error": .string(error)]
        }
    }

    var state: JSON {
        if case .secret = self { ["saved": true] } else { body }
    }

    init?(state: JSON) {
        if let done = state["done"]?.array {
            self = .done(done.compactMap(\.number).map(Int.init))
        } else if let option = state["option"]?.number {
            self = .option(Int(option))
        } else if let text = state["text"]?.string {
            self = .text(text)
        } else if case .object(let values)? = state["values"] {
            self = .values(values)
        } else if case .object(let result)? = state["result"] {
            self = .result(result)
        } else if state["approved"]?.bool == true {
            self = .approved
        } else if state["refused"]?.bool == true {
            self = .refused
        } else if let error = state["error"]?.string {
            self = .error(error)
        } else if state["saved"]?.bool == true {
            self = .secret("")
        } else {
            return nil
        }
    }
}
