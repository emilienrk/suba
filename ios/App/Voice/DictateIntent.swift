import AppIntents
import SubaCore

/// The Action button. It listens without opening the app, and a second press sends. The app only comes on the screen when iOS
/// refuses the microphone in the background, or when something has to be asked first.
///
/// `LiveActivityIntent` too: this is what may start an activity from the background, and iOS wants one before the microphone.
struct DictateIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dicter à un agent"
    static let description = IntentDescription("Écoute, et envoie dans une nouvelle discussion au second appui.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static var parameterSummary: some ParameterSummary { Summary("Dicter à \(\.$agent)") }

    @Parameter(title: "Agent", description: "Sans choix, l’agent par défaut.") var agent: AgentEntity?

    func perform() async throws -> some IntentResult {
        if await !SpokenMessage.shared.press(agent: agent?.id) {
            try await continueInForeground(alwaysConfirm: false)
            await SpokenMessage.shared.listenOnScreen(agent: agent?.id)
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
    @MainActor func allEntities() async -> [AgentEntity] {
        AppModel.shared.client?.agents.map { AgentEntity(id: $0.id, name: $0.name) } ?? []
    }

    func entities(for ids: [String]) async -> [AgentEntity] {
        await allEntities().filter { ids.contains($0.id) }
    }
}

/// What the settings of the Action button offer: one line for the default agent, and one for each agent.
struct SubaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DictateIntent(), phrases: ["Dicter avec \(.applicationName)", "Dicter à \(\.$agent) avec \(.applicationName)"],
            shortTitle: "Dicter", systemImageName: "mic")
    }
}
