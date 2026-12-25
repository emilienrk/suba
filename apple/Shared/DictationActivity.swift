import ActivityKit
import AppIntents
import SubaCore

/// The Live Activity of what the Action button dictates. Out of the app, iOS closes the microphone when there is none.
struct DictationActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable {
            case listening
            /// The microphone is closed, and the user chooses.
            case waiting
            case sending, sent
            /// Nothing was heard.
            case silent
        }

        var phase: Phase
        /// The last words.
        var text = ""
    }

    var agent: String
    var avatar: Agent.Avatar?
    var startedAt: Date
}

/// What the buttons of the activity do. iOS runs them in the app, in the background, without opening it.
enum DictationAction: Sendable {
    case send, cancel

    /// Set by the app at launch, before iOS runs anything in it.
    @MainActor static var perform: (@MainActor (DictationAction) async -> Void)?
}

struct SendDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Envoyer ce qui est dicté"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await DictationAction.perform?(.send)
        return .result()
    }
}

struct CancelDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Jeter ce qui est dicté"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await DictationAction.perform?(.cancel)
        return .result()
    }
}
