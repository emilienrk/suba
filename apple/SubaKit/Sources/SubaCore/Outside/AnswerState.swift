import Foundation

/// What a Live Activity shows: the `content-state` of `docs/api.md`. iOS decodes what the server sends by itself, without our
/// names nor our dates: hence the keys and the seconds.
public struct AnswerState: Codable, Hashable, Sendable {
    public struct Question: Codable, Hashable, Sendable {
        public var block: String
        /// These two are missing when the content is hidden.
        public var text: String?
        /// The first three.
        public var options: [String]?
    }

    public var status: Message.Status
    public var actions: Int
    /// Seconds since 1970.
    public var startedAt: Double?
    /// The answer, or the user's message before there is one.
    public var message: String
    public var hidden: Bool
    public var question: Question?
    /// The last thing that the agent said before it went on working. Missing when the content is hidden, and while a question is open.
    /// A stopped answer keeps it: when the height of an activity changes, iOS folds the pile, and « Reprendre » then takes two touches.
    public var said: String?
    /// « Arrêter » was pressed, and the server has not said that it is done. Never from the server.
    public var isStopping: Bool?

    enum CodingKeys: String, CodingKey {
        case status, actions, message, hidden, question, said
        case startedAt = "started_at"
        case isStopping = "is_stopping"
    }

    public var start: Date? { startedAt.map(Date.init(timeIntervalSince1970:)) }

    /// Before the server says anything.
    public init(waiting message: String, since date: Date, hidden: Bool) {
        (status, actions, startedAt, self.message, self.hidden) = (.queued, 0, date.timeIntervalSince1970, message, hidden)
    }

    /// The same as what `push.py` makes of an answer. `actions` counts those of an answer that is not over.
    public init(_ answer: Message, actions: Int, said: String? = nil, hidden: Bool) {
        status = answer.status
        self.actions = answer.isUnderWay ? actions : answer.actions ?? actions
        startedAt = answer.startedAt?.timeIntervalSince1970
        message = answer.id
        self.hidden = hidden
        if answer.isUnderWay, let block = answer.blocks.first(where: { $0.open && $0.type == "question" }),
           case .question(let asked) = block.content {
            question = Question(block: block.id, text: hidden ? nil : asked.question, options: hidden ? nil : Array(asked.options.prefix(3)))
        } else if !hidden {
            self.said = said
        }
    }
}

extension Message {
    /// An answer that is not over, even if its work has not begun.
    var isUnderWay: Bool { role == .agent && (status == .running || status == .queued) }
}
