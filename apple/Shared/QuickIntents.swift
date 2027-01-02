import AppIntents

/// What the app does for the intents below. The widgets and the controls name them too, but iOS runs them in the app.
@MainActor protocol QuickAccess {
    var agents: [AgentEntity] { get }
    /// Without an agent, the default one. The same for the others.
    func newConversation(with agent: String?)
    func sendPhoto(to agent: String?)
    /// False when the app has to be on the screen: see `listenOnScreen`.
    func dictate(to agent: String?) async -> Bool
    func listenOnScreen(for agent: String?) async
}

enum Quick {
    /// Set by the app at launch, before iOS runs anything in it. Null in the widgets.
    @MainActor static var app: (any QuickAccess)?
}

/// One of the three things that Siri, Spotlight, a control, a widget or the Action button can ask.
protocol QuickIntent: AppIntent {
    static var symbol: String { get }
}

struct NewConversationIntent: QuickIntent {
    static let title: LocalizedStringResource = "Nouvelle discussion"
    static let description = IntentDescription("Ouvre une nouvelle discussion avec un agent.")
    static let supportedModes: IntentModes = .foreground
    static let symbol = "square.and.pencil"
    static var parameterSummary: some ParameterSummary { Summary("Nouvelle discussion avec \(\.$agent)") }

    @Parameter(title: "Agent", description: "Sans choix, l’agent par défaut.") var agent: AgentEntity?

    @MainActor func perform() async throws -> some IntentResult {
        Quick.app?.newConversation(with: agent?.id)
        return .result()
    }
}

struct SendPhotoIntent: QuickIntent {
    static let title: LocalizedStringResource = "Envoyer une photo"
    static let description = IntentDescription("Choisis des photos, puis écris dans une nouvelle discussion où elles sont déjà jointes.")
    static let supportedModes: IntentModes = .foreground
    static let symbol = "photo"
    static var parameterSummary: some ParameterSummary { Summary("Envoyer une photo à \(\.$agent)") }

    @Parameter(title: "Agent", description: "Sans choix, l’agent par défaut.") var agent: AgentEntity?

    @MainActor func perform() async throws -> some IntentResult {
        Quick.app?.sendPhoto(to: agent?.id)
        return .result()
    }
}

/// The Action button. It listens without opening the app, and a second press sends. The app only comes on the screen when iOS
/// refuses the microphone in the background, or when something has to be asked first.
///
/// `LiveActivityIntent` too: this is what may start an activity from the background, and iOS wants one before the microphone.
struct DictateIntent: QuickIntent, AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dicter à un agent"
    static let description = IntentDescription("Écoute, et envoie dans une nouvelle discussion au second appui.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let symbol = "mic"
    static var parameterSummary: some ParameterSummary { Summary("Dicter à \(\.$agent)") }

    @Parameter(title: "Agent", description: "Sans choix, l’agent par défaut.") var agent: AgentEntity?

    @MainActor func perform() async throws -> some IntentResult {
        guard let app = Quick.app else { return .result() }
        if await !app.dictate(to: agent?.id) {
            try await continueInForeground(alwaysConfirm: false)
            await app.listenOnScreen(for: agent?.id)
        }
        return .result()
    }
}

struct AgentEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let defaultQuery = AgentQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AgentQuery: EnumerableEntityQuery {
    @MainActor func allEntities() async -> [AgentEntity] { Quick.app?.agents ?? [] }

    /// One that was deleted keeps its place: left out, iOS would run the intent as if nobody had been chosen.
    func entities(for ids: [String]) async -> [AgentEntity] {
        let agents = await allEntities()
        return ids.map { id in agents.first { $0.id == id } ?? AgentEntity(id: id, name: String(localized: "Agent introuvable")) }
    }
}
