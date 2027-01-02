import AppIntents
import SubaCore

/// A conversation to go on with, or to read.
struct ConversationEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Discussion"
    static let defaultQuery = ConversationQuery()

    let id: String
    let title: String
    /// The name of its agent.
    let agent: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(agent)") }
}

struct ConversationQuery: EntityStringQuery {
    @MainActor func suggestedEntities() async -> [ConversationEntity] { await find { _ in true } }

    @MainActor func entities(matching words: String) async -> [ConversationEntity] { await find { $0.name.localizedStandardContains(words) } }

    @MainActor private func find(_ isIt: (Conversation) -> Bool) async -> [ConversationEntity] {
        guard await AppModel.shared.catchUp(), let client = AppModel.shared.client, let rows = try? client.store.conversations(.personal) else { return [] }
        return rows.map(\.conversation).filter { !$0.locked && isIt($0) }.map { entity($0, client) }
    }

    /// Those that a shortcut has already. One that was locked or deleted since keeps its place: without it, iOS would run the action as if no
    /// conversation had been chosen.
    @MainActor func entities(for ids: [String]) async -> [ConversationEntity] {
        ids.map { id in
            guard let client = AppModel.shared.client, let found = try? client.store.conversation(id) else {
                return ConversationEntity(id: id, title: String(localized: "Discussion introuvable"), agent: "")
            }
            return found.locked ? ConversationEntity(id: id, title: String(localized: "Discussion verrouillée"), agent: "") : entity(found, client)
        }
    }

    @MainActor private func entity(_ found: Conversation, _ client: Client) -> ConversationEntity {
        ConversationEntity(id: found.id, title: found.name, agent: client.agent(found.agent)?.name ?? "")
    }
}

struct TaskEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tâche"
    static let defaultQuery = TaskQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct TaskQuery: EntityQuery {
    @MainActor func suggestedEntities() async -> [TaskEntity] {
        guard await AppModel.shared.catchUp() else { return [] }
        return tasks.filter { $0.doneAt == nil && !isLocked($0) }.map { TaskEntity(id: $0.id, title: $0.title) }
    }

    @MainActor func entities(for ids: [String]) async -> [TaskEntity] {
        let tasks = tasks
        return ids.map { id in
            guard let task = tasks.first(where: { $0.id == id }) else { return TaskEntity(id: id, title: String(localized: "Tâche introuvable")) }
            return TaskEntity(id: id, title: isLocked(task) ? String(localized: "Tâche verrouillée") : task.title)
        }
    }

    /// Not those of the client, which come a moment after the database.
    @MainActor private var tasks: [ScheduledTask] { (try? AppModel.shared.client?.store.catalog().tasks) ?? [] }

    @MainActor private func isLocked(_ task: ScheduledTask) -> Bool { (try? AppModel.shared.client?.store.isLocked(task)) ?? true }
}

extension AppModel {
    /// What is offered may have been locked or deleted elsewhere. False when the server does not want this iPhone any more, for example.
    fileprivate func catchUp() async -> Bool {
        var isAllowed = false
        await wake { isAllowed = (try? await $0.client.catchUp()) != nil }
        return isAllowed
    }
}

/// Whose last answer a shortcut reads.
@UnionValue
enum AnswerSource {
    case task(TaskEntity)
    case agent(AgentEntity)
    case conversation(ConversationEntity)
}

extension AnswerSource {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Origine de la réponse"
    static let caseDisplayRepresentations: [Cases: DisplayRepresentation] = [.task: "Tâche", .agent: "Agent", .conversation: "Discussion"]

    var value: Requests.Source {
        switch self {
        case .task(let task): .task(task.id)
        case .agent(let agent): .agent(agent.id)
        case .conversation(let conversation): .conversation(conversation.id)
        }
    }
}
