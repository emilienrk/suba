import ActivityKit
import Foundation

/// The Live Activity of an answer: started by the app, updated by the server, drawn by the widgets.
struct AnswerActivity: ActivityAttributes {
    /// The `content-state` of `docs/api.md`. iOS decodes it by itself, without our names nor our dates: hence the keys and the
    /// seconds.
    struct ContentState: Codable, Hashable {
        struct Question: Codable, Hashable {
            var block: String
            /// These two are missing when the content is hidden.
            var text: String?
            var options: [String]?
        }

        var status: String
        var actions: Int
        /// Seconds since 1970.
        var startedAt: Double?
        /// The answer.
        var message: String
        var hidden: Bool
        var question: Question?

        enum CodingKeys: String, CodingKey {
            case status, actions, message, hidden, question
            case startedAt = "started_at"
        }
    }

    var conversation: String
    var title: String
    var agent: String
}
