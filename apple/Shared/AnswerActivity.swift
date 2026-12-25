import ActivityKit
import AppIntents
import SubaCore

/// The Live Activity of the work in a conversation: started by the app, updated by the server, drawn by the widgets.
struct AnswerActivity: ActivityAttributes {
    typealias ContentState = AnswerState

    var conversation: String
    // Empty when the content is hidden.
    var title: String
    var agent: String
    var avatar: Agent.Avatar?
}

/// What the buttons of the activity do. iOS runs them in the app, in the background, without opening it.
enum ActivityAction: Sendable {
    case stop(conversation: String, message: String)
    case resume(conversation: String, message: String)
    case choose(Int, block: String, conversation: String, message: String)

    /// Set by the app at launch, before iOS runs anything in it.
    @MainActor static var perform: (@MainActor (ActivityAction) async -> Void)?
}

struct StopAnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Arrêter l’agent"
    static let isDiscoverable = false

    @Parameter(title: "Discussion") var conversation: String
    @Parameter(title: "Message") var message: String

    init() {}
    init(conversation: String, message: String) { (self.conversation, self.message) = (conversation, message) }

    func perform() async throws -> some IntentResult {
        await ActivityAction.perform?(.stop(conversation: conversation, message: message))
        return .result()
    }
}

struct ResumeAnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Reprendre le travail"
    static let isDiscoverable = false

    @Parameter(title: "Discussion") var conversation: String
    @Parameter(title: "Message") var message: String

    init() {}
    init(conversation: String, message: String) { (self.conversation, self.message) = (conversation, message) }

    func perform() async throws -> some IntentResult {
        await ActivityAction.perform?(.resume(conversation: conversation, message: message))
        return .result()
    }
}

struct ChooseOptionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Répondre à la question"
    static let isDiscoverable = false

    @Parameter(title: "Choix") var option: Int
    @Parameter(title: "Question") var block: String
    @Parameter(title: "Discussion") var conversation: String
    @Parameter(title: "Message") var message: String

    init() {}
    init(option: Int, block: String, conversation: String, message: String) {
        (self.option, self.block, self.conversation, self.message) = (option, block, conversation, message)
    }

    func perform() async throws -> some IntentResult {
        await ActivityAction.perform?(.choose(option, block: block, conversation: conversation, message: message))
        return .result()
    }
}
