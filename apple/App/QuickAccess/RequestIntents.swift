import AppIntents
import SubaCore
import SubaUI
import UIKit

// What a shortcut asks without the app, to give the text of an answer to its next step.
//
// They run while the iPhone is locked, or no automation could read anything aloud in a car. Raccourcis has a switch for that on each shortcut. So
// they say nothing by themselves, in no dialog, and have no phrase for Siri, who would read an answer to whoever holds the iPhone.

/// One that may wait for an agent.
///
/// An intent names `AppIntent` too: by this protocol alone, the compiler takes it for a type that nobody uses, and leaves it out of the app.
protocol WaitingIntent: LongRunningIntent, CancellableIntent {}

extension WaitingIntent {
    /// iOS leaves more than thirty seconds to a work that says how far it is, and shows it with a button to stop. That only ends the shortcut: the
    /// agent would leave its work half done, and nobody said that it should.
    func wait<Value: Sendable>(for agent: String? = nil, _ work: @escaping @MainActor (Outside) async throws -> Value) async throws -> Value {
        try await performBackgroundTask {
            let following = Task { await follow(agent) }
            defer { following.cancel() }
            return try await AppModel.shared.request(work)
        } onCancel: { _ in }
    }

    /// Nobody knows how long an agent takes: the bar is slower and slower, and never comes to its end.
    @MainActor private func follow(_ agent: String?) async {
        let isHidden = AppModel.shared.client?.device?.notify.hide != false
        progress.localizedDescription = agent.flatMap { isHidden ? nil : String(localized: "\($0) travaille") } ?? String(localized: "Un agent travaille")
        progress.totalUnitCount = 1_000_000
        let start = ContinuousClock.now
        repeat {
            let seconds = Double((ContinuousClock.now - start).components.seconds)
            progress.completedUnitCount = Int64(1_000_000 * seconds / (seconds + 60))
        } while (try? await Task.sleep(for: .seconds(1))) != nil
    }
}

struct AskIntent: AppIntent, WaitingIntent {
    static let title: LocalizedStringResource = "Demander à un agent"
    static let description = IntentDescription(
        "Envoie une demande sans ouvrir l’app, et donne le texte de la réponse à l’action suivante.", resultValueName: "Réponse")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static var parameterSummary: some ParameterSummary {
        When(\.$conversation, .hasAnyValue) {
            Summary("Demander \(\.$text) dans \(\.$conversation)") {
                \.$content
                \.$files
                \.$waits
            }
        } otherwise: {
            Summary("Demander \(\.$text) à \(\.$agent)") {
                \.$conversation
                \.$content
                \.$files
                \.$waits
            }
        }
    }

    @Parameter(title: "Demande", inputOptions: .init(keyboardType: .default, multiline: true), requestValueDialog: "Que veux-tu demander ?") var text: String
    @Parameter(title: "Agent", description: "Sans choix, l’agent par défaut, dans une nouvelle discussion.") var agent: AgentEntity?
    @Parameter(title: "Discussion", description: "Pour continuer une discussion, avec son agent.") var conversation: ConversationEntity?
    @Parameter(title: "Contenu", description: "Un texte ou un lien à lire, que l’agent ne prend pas pour une demande de ta part.", inputOptions: .init(keyboardType: .default, multiline: true))
    var content: String?
    @Parameter(title: "Fichiers") var files: [IntentFile]?
    @Parameter(title: "Attendre la réponse", default: true) var waits: Bool

    /// Chosen here: if iOS runs the same action again, the server still gets one message, in one conversation.
    private let message = newID(), newConversation = newID()

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let content = content?.trimmed ?? ""
        // A dictation that heard nothing, for example.
        if text.trimmed.isEmpty, content.isEmpty, files?.isEmpty != false { throw $text.needsValueError() }
        return .result(value: try await wait(for: conversation?.agent ?? agent?.name) { outside in
            let client = outside.client, folder = URL.temporaryDirectory.appending(path: message, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: folder) }
            var message = OutgoingMessage(id: message, text: text.trimmed, shared: content.isEmpty ? nil : content), attachments: [Attachment] = []
            for file in files ?? [] { attachments.append(try await file.prepared(in: folder)) }
            if conversation == nil {
                let chosen = if let agent { client.agent(agent.id) } else { client.agents.first }
                guard let chosen else { throw NoAnswer.gone }
                message.agent = chosen.id
            }
            return try await outside.requests.ask(message, with: attachments, in: conversation?.id ?? newConversation, waits: waits)
        })
    }
}

struct LastAnswerIntent: AppIntent {
    static let title: LocalizedStringResource = "Dernière réponse"
    static let description = IntentDescription(
        "Donne le texte de la dernière réponse d’un agent, d’une discussion ou d’une tâche à l’action suivante.", resultValueName: "Réponse")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static var parameterSummary: some ParameterSummary { Summary("Dernière réponse de \(\.$source)") }

    @Parameter(title: "De qui", requestValueDialog: "La dernière réponse de qui ?") var source: AnswerSource

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await AppModel.shared.request { try await $0.requests.lastAnswer(of: source.value) })
    }
}

struct RunTaskIntent: AppIntent, WaitingIntent {
    static let title: LocalizedStringResource = "Lancer une tâche"
    static let description = IntentDescription(
        "Lance maintenant une de tes tâches, et peut attendre ce qu’elle écrit.", resultValueName: "Réponse")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static var parameterSummary: some ParameterSummary { Summary("Lancer \(\.$task)") { \.$waits } }

    @Parameter(title: "Tâche", requestValueDialog: "Quelle tâche ?") var task: TaskEntity
    @Parameter(title: "Attendre la réponse", default: true) var waits: Bool

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        .result(value: try await wait { try await $0.requests.run(task.id, waits: waits) })
    }
}

extension IntentFile {
    /// As the app would send it.
    fileprivate func prepared(in folder: URL) async throws -> Attachment {
        @Sendable func prepare(_ url: URL) async throws -> Attachment {
            try await Preparation.prepare(url, name: filename, original: SharedFolder.sendsOriginals, in: folder)
        }
        if let fileURL { return try await PickedFile.reading(fileURL, prepare) }
        let copy = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: copy)
        return try await prepare(copy)
    }
}

extension AppModel {
    /// An error is in the words of the user: iOS shows it.
    fileprivate func request<Value>(_ work: (Outside) async throws -> Value) async throws -> Value {
        do {
            guard let value = try await waitAwake(work) else {
                // The keychain does not answer either before the first unlock.
                throw AppIntentError(description: "Cet iPhone n’est pas relié à ton serveur, ou il vient de redémarrer. Déverrouille-le, puis ouvre Suba.")
            }
            return value
        } catch let error as AppIntentError {
            throw error
        } catch {
            let problem = error is CancellationError ? NoAnswer.works : error as? NoAnswer
            let words = client.flatMap { problem?.words($0) } ?? (error as? FileProblem)?.words ?? error.words()
            throw AppIntentError(description: "\(words)")
        }
    }
}
