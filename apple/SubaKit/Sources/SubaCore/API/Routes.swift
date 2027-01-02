import Foundation

extension String {
    /// For a name that goes into a path.
    fileprivate var escaped: String { addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? self }
}

/// What the user writes and shares, as `POST /conversations/{id}/messages` takes it.
public struct OutgoingMessage: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    /// A text or a link from another app: not the user's words.
    public var shared: String?
    /// To be sent after the message.
    public var files: [NewFile]?
    /// Files that are already on the server.
    public var attach: [String]?
    // For the first message of a conversation. The server does not look at them later.
    public var agent: String?
    public var backend: String?
    public var model: String?
    public var effort: String?
    /// What a neutral agent begins with: the server has its text.
    public var opening: Bool?

    /// Begins a conversation with a neutral agent.
    public init(openingWith agent: Agent) {
        self.init(text: "")
        (self.agent, opening) = (agent.id, true)
    }

    public init(id: String = newID(), text: String, shared: String? = nil, files: [NewFile]? = nil, attach: [String]? = nil) {
        self.id = id
        self.text = text
        self.shared = shared
        self.files = files
        self.attach = attach
    }
}

// MARK: Conversations and messages

extension API {
    /// Everything but the messages, as JSON: the database keeps the objects as they are.
    func bootstrap() async throws -> Data {
        try await call(.get, "/bootstrap")
    }

    /// The last change of a conversation or a task. Nothing says only that, and the `rev` of the whole also counts what the stream never tells.
    func lastChange() async throws -> Store.Place {
        struct Dated: Decodable { var rev: Int }
        struct Everything: Decodable { var epoch: String, conversations: [Dated], tasks: [Dated] }
        let now = try Wire.decode(Everything.self, from: await call(.get, "/bootstrap", timeout: 10))
        return Store.Place(epoch: now.epoch, revision: (now.conversations + now.tasks).map(\.rev).max() ?? 0)
    }

    /// Where a message of the user goes: it waits for the end of the answer being written. Not in the body: a server from before that
    /// refuses the keys that it does not know, and lets the message join the answer.
    static func sending(to conversation: String) -> String { "/conversations/\(conversation)/messages?hold=1" }

    /// The last 40 messages, or the 40 before a position, as JSON.
    func messages(_ conversation: String, before: Int? = nil) async throws -> Data {
        try await call(.get, "/conversations/\(conversation)/messages", query: ["before": before.map(String.init)])
    }

    /// The messages on both sides of a position.
    public func messages(_ conversation: String, around position: Int) async throws -> [Message] {
        struct Answer: Decodable { var messages: [Message] }
        let answer: Answer = try await get("/conversations/\(conversation)/messages", query: ["around": String(position)])
        return answer.messages
    }

    /// Returns once the turn is over. Also cancels every `retryAt`.
    public func stop(_ conversation: String) async throws {
        _ = try await call(.post, "/conversations/\(conversation)/stop")
    }

    public func deleteConversations(_ ids: [String]) async throws {
        _ = try await call(.post, "/conversations/delete", body: ["ids": ids])
    }

    /// `before` is the `n` of the last message found.
    public func search(_ text: String, agent: String? = nil, before: Int? = nil) async throws -> [Found] {
        struct Answer: Decodable { var found: [Found] }
        let answer: Answer = try await get("/search", query: ["q": text, "agent": agent, "before": before.map(String.init)])
        return answer.found
    }

    public func steps(_ message: String) async throws -> [Step] {
        struct Answer: Decodable { var steps: [Step] }
        let answer: Answer = try await get("/messages/\(message)/steps")
        return answer.steps
    }

    /// A turn that failed. Another `backend` becomes the conversation's.
    public func retry(_ message: String, backend: String? = nil) async throws {
        _ = try await call(.post, "/messages/\(message)/retry", body: ["backend": backend])
    }

    /// The last turn, stopped or interrupted.
    public func resume(_ message: String) async throws {
        _ = try await call(.post, "/messages/\(message)/resume")
    }

    /// A message that is held: it joins the answer being written, after those that wait before it.
    public func join(_ message: String) async throws {
        _ = try await call(.post, "/messages/\(message)/join")
    }

    /// A message that no agent has had yet.
    public func deleteMessage(_ message: String) async throws {
        _ = try await call(.delete, "/messages/\(message)")
    }

    /// This message and what follows, up to the last one shown. `conflict`: more has come since.
    public func goBack(to message: String, through last: String) async throws {
        _ = try await call(.delete, "/messages/\(message)", query: ["through": last])
    }

    /// A new conversation from this answer. Its messages come by the stream.
    public func branch(_ message: String, into conversation: String) async throws {
        _ = try await call(.post, "/messages/\(message)/branch", body: ["conversation": conversation])
    }

    /// An answer read aloud: the address of an MP3, for the caller to move.
    public func speech(_ message: String) async throws -> URL {
        try await download("/messages/\(message)/speech")
    }

    /// The token of the Live Activity of a message, or of its answer.
    public func setActivity(_ message: String, token: String) async throws {
        _ = try await call(.put, "/messages/\(message)/activity", body: ["token": token])
    }

    /// At once, for what never waits: a secret, and what the iPhone was asked. The rest goes by the outbox.
    public func answer(_ block: String, _ answer: BlockAnswer) async throws -> Message {
        try Wire.decode(from: await call(.post, "/blocks/\(block)", body: answer.body))
    }

    public func commands(backend: String, agent: String? = nil) async throws -> [Command] {
        struct Answer: Decodable { var commands: [Command] }
        let answer: Answer = try await get("/commands", query: ["backend": backend, "agent": agent])
        return answer.commands
    }
}

// MARK: Files

extension API {
    /// The latest first, whatever the order of `query`. `before` is the date of the last one found.
    public func filePage(_ query: FileQuery = FileQuery(), before: Date? = nil) async throws -> FilePage {
        try await get("/files", query: [
            "q": query.text, "kind": query.kind?.rawValue, "folder": query.folder, "before": before.map { String($0.timeIntervalSince1970) },
        ])
    }

    public func files(_ text: String = "", kind: File.Kind? = nil) async throws -> [File] {
        try await filePage(FileQuery(text: text, kind: kind)).files
    }

    /// Null takes them out of their folder.
    public func put(_ files: [String], in folder: String?) async throws {
        let body: [String: JSON] = ["ids": .array(files.map(JSON.string)), "folder": folder.map(JSON.string) ?? .null]
        _ = try await call(.patch, "/files", body: body)
    }

    /// Their messages stay, without their content. `invalid`: this server is too old.
    public func deleteFiles(_ ids: [String]) async throws {
        _ = try await call(.post, "/files/delete", body: ["ids": ids])
    }

    /// The address of a temporary copy, for the caller to move.
    public func file(_ id: String) async throws -> URL {
        try await download("/files/\(id)")
    }

    /// The same, for its preview. `not_found`: it has none.
    public func preview(_ id: String) async throws -> URL {
        try await download("/files/\(id)/preview")
    }

    /// A JPEG or a PNG, of 1 MB at most.
    public func setPreview(_ id: String, _ image: Data) async throws {
        _ = try await call(.put, "/files/\(id)/preview", content: image, type: "image/jpeg")
    }

    /// What is still missing of a file that this device sends.
    public func parts(_ id: String) async throws -> Upload {
        try await get("/files/\(id)/parts")
    }
}

// MARK: Incognito

extension API {
    /// The conversation exists from now on: its state comes by the stream, in memory only.
    public func openIncognito(_ id: String, agent: String) async throws {
        _ = try await call(.post, "/incognito", body: ["id": id, "agent": agent])
    }

    /// Makes it a conversation like the others.
    public func keepIncognito(_ id: String) async throws {
        _ = try await call(.post, "/incognito/\(id)/keep")
    }

    public func closeIncognito(_ id: String) async throws {
        _ = try await call(.delete, "/incognito/\(id)")
    }

    /// At once, without the outbox: nothing of it may be written on the iPhone.
    /// `onlyThere`: the server refuses when the incognito conversation is over, instead of beginning one that stays. An older one does not.
    public func sendIncognito(_ message: OutgoingMessage, to conversation: String, onlyThere: Bool = false) async throws -> [Upload] {
        struct Answer: Decodable { var uploads: [Upload] }
        let data = try await call(.post, Self.sending(to: conversation) + (onlyThere ? "&incognito=1" : ""), body: message)
        return try Wire.decode(Answer.self, from: data).uploads
    }
}

private struct AddedProvider: Encodable { var name: String, url: String, models: [String], key: String }

// MARK: Agents and secrets

extension API {
    /// With its instructions.
    public func agent(_ id: String) async throws -> Agent {
        try await get("/agents/\(id)")
    }

    public func addAgent(_ agent: AgentChanges) async throws -> Agent {
        try Wire.decode(from: await call(.post, "/agents", body: agent))
    }

    @discardableResult
    public func changeAgent(_ id: String, _ changes: AgentChanges) async throws -> Agent {
        try Wire.decode(from: await call(.patch, "/agents/\(id)", body: changes))
    }

    public func deleteAgent(_ id: String) async throws {
        _ = try await call(.delete, "/agents/\(id)")
    }

    /// Takes a few seconds: the server asks each CLI.
    public func backends() async throws -> [Backend] {
        struct Answer: Decodable { var backends: [Backend] }
        let answer: Answer = try await get("/backends")
        return answer.backends.map(\.named)
    }

    /// Returns once the link is there, up to a minute later.
    public func startLogin(_ backend: String, account: String? = nil) async throws -> Login {
        try Wire.decode(from: await call(.post, "/backends/\(backend)/login", body: ["account": account], timeout: 70))
    }

    public func login(_ backend: String) async throws -> Login {
        try await get("/backends/\(backend)/login")
    }

    public func giveLoginCode(_ backend: String, _ code: String) async throws -> Login {
        try Wire.decode(from: await call(.post, "/backends/\(backend)/login/code", body: ["code": code]))
    }

    public func cancelLogin(_ backend: String) async throws {
        _ = try await call(.delete, "/backends/\(backend)/login")
    }

    public func providers(of backend: String) async throws -> Providers {
        try await get("/backends/\(backend)/providers")
    }

    /// It serves at once. False: the key that it replaces is still there.
    @discardableResult
    public func addKey(
        _ key: String, to provider: String, of backend: String, answers: [String: String] = [:], replacing former: String? = nil
    ) async throws -> Bool {
        struct Body: Encodable { var key: String, answers: [String: String], replaces: String? }
        struct Answer: Decodable { var replaced: Bool }
        let body = Body(key: key, answers: answers, replaces: former)
        return try Wire.decode(Answer.self, from: await call(.put, "/backends/\(backend)/providers/\(provider.escaped)/key", body: body, timeout: 60)).replaced
    }

    /// One with an address of its own. Without `models`, they are those that this address lists.
    public func addProvider(name: String, url: String, models: [String] = [], key: String = "", to backend: String) async throws {
        _ = try await call(.post, "/backends/\(backend)/providers", body: AddedProvider(name: name, url: url, models: models, key: key), timeout: 90)
    }

    /// Without `key`, the one that it has stays. False: the key that it replaces is still there.
    @discardableResult
    public func changeProvider(_ id: String, name: String, url: String, models: [String] = [], key: String = "", of backend: String) async throws -> Bool {
        struct Answer: Decodable { var replaced: Bool }
        let body = AddedProvider(name: name, url: url, models: models, key: key)
        return try Wire.decode(Answer.self, from: await call(.put, "/backends/\(backend)/providers/\(id.escaped)", body: body, timeout: 90)).replaced
    }

    /// With its key.
    public func removeProvider(_ id: String, from backend: String) async throws {
        _ = try await call(.delete, "/backends/\(backend)/providers/\(id.escaped)", timeout: 60)
    }

    public func disconnect(_ connection: String, from backend: String) async throws {
        _ = try await call(.delete, "/backends/\(backend)/connections/\(connection.escaped)", timeout: 60)
    }

    /// Null: a server that is too old to list them.
    public func mcpServers() async throws -> [MCPServer]? {
        struct Answer: Decodable { var servers: [MCPServer] }
        do {
            let answer: Answer = try await get("/mcp-servers")
            return answer.servers
        } catch let error as APIError where error.code == .notFound {
            return nil
        }
    }

    /// Null: a server that is too old to have a choice of them.
    public func skills() async throws -> [Skill]? {
        struct Answer: Decodable { var skills: [Skill] }
        do {
            let answer: Answer = try await get("/skills")
            return answer.skills
        } catch let error as APIError where error.code == .notFound {
            return nil
        }
    }

    public func secrets() async throws -> [SecretName] {
        struct Answer: Decodable { var secrets: [SecretName] }
        let answer: Answer = try await get("/secrets")
        return answer.secrets
    }

    /// A new value, or the agents that get it, or both.
    public func setSecret(_ name: String, value: String? = nil, kind: SecretKind? = nil, agents: [String]? = nil) async throws {
        struct Body: Encodable {
            var value: String?
            var kind: SecretKind?
            var agents: [String]?
        }
        _ = try await call(.put, "/secrets/\(name.escaped)", body: Body(value: value, kind: kind == .variable ? nil : kind, agents: agents))
    }

    public func deleteSecret(_ name: String) async throws {
        _ = try await call(.delete, "/secrets/\(name.escaped)")
    }
}

// MARK: Tasks, memory and the server

extension API {
    @discardableResult
    public func changeTask(_ id: String, _ changes: TaskChanges) async throws -> ScheduledTask {
        try Wire.decode(from: await call(.patch, "/tasks/\(id)", body: changes))
    }

    public func deleteTask(_ id: String) async throws {
        _ = try await call(.delete, "/tasks/\(id)")
    }

    /// The agent of its conversation hears of it with the next message, or at once with `wake`.
    public func finishTask(_ id: String, wake: Bool = false) async throws {
        _ = try await call(.post, "/tasks/\(id)/done", body: ["wake": wake])
    }

    public func unfinishTask(_ id: String) async throws {
        _ = try await call(.delete, "/tasks/\(id)/done")
    }

    public func runTask(_ id: String) async throws {
        _ = try await call(.post, "/tasks/\(id)/run")
    }

    public func memory() async throws -> Memory {
        try await get("/memory")
    }

    /// The general one, or that of an agent.
    public func changeMemory(of agent: String? = nil, file: String, text: String) async throws -> Memory {
        var body = ["file": file, "text": text]
        body["agent"] = agent
        return try Wire.decode(from: await call(.patch, "/memory", body: body))
    }

    public func undoMemory(_ change: String) async throws -> Memory {
        try Wire.decode(from: await call(.post, "/memory/changes/\(change)/undo"))
    }

    /// The app asks through `Client.usage`, which tells the widgets.
    func usage(timeout: TimeInterval? = nil) async throws -> Usage {
        try Wire.decode(from: await call(.get, "/usage", timeout: timeout))
    }

    /// `notFound`: the server is older than this.
    public func usageHistory(days: Int) async throws -> UsageHistory {
        try await get("/usage/history", query: ["days": String(days)])
    }

    public func voices() async throws -> [ServerVoice] {
        struct Answer: Decodable { var voices: [ServerVoice] }
        let answer: Answer = try await get("/voices")
        return answer.voices
    }

    /// With `checks`, it takes a few seconds.
    public func status(checks: Bool = false) async throws -> ServerStatus {
        try await get("/status", query: ["checks": checks ? "1" : nil])
    }

    /// Its progress is in `status`.
    public func update() async throws {
        _ = try await call(.post, "/update")
    }

    /// The address of a temporary `.tar.gz`, for the caller to move. The server says nothing while it writes it.
    public func export() async throws -> URL {
        try await download("/export", timeout: 600)
    }

    /// Null: never.
    public func archive(afterDays days: Int?) async throws -> ServerSettings {
        try Wire.decode(from: await call(.patch, "/settings", body: ["archive_after_days": days]))
    }

    /// In the place of all those that the server has.
    func choose(_ models: ModelChoices) async throws -> ServerSettings {
        try Wire.decode(from: await call(.patch, "/settings", body: ["model_choices": models]))
    }

    /// `bootstrap` gives them too, with everything else. A change of nothing asks for them alone.
    func settings() async throws -> ServerSettings {
        try Wire.decode(from: await call(.patch, "/settings", body: [String: String]()))
    }

    // The screens read `Client.devices`, which the stream keeps up to date, and change the conversations through the outbox:
    // these two are for the extensions and the tests.

    public func devices() async throws -> [Device] {
        struct Answer: Decodable { var devices: [Device] }
        let answer: Answer = try await get("/devices")
        return answer.devices
    }

    public func changeConversations(_ ids: [String], _ changes: ConversationChanges) async throws {
        var body = try Wire.decode([String: JSON].self, from: Wire.encode(changes))
        body["ids"] = .array(ids.map(JSON.string))
        _ = try await call(.patch, "/conversations", body: body)
    }

    public func changeDevice(_ id: String, _ changes: DeviceChanges) async throws {
        _ = try await call(.patch, "/devices/\(id)", body: changes)
    }

    /// What the widgets of this device show. `push` is Apple's token for them: without it, nobody tells them that it has changed.
    /// `notFound`: the server is older than this.
    public func glance(push: DeviceChanges.Push?) async throws -> Glance {
        try Wire.decode(from: await call(.post, "/glance", body: push, timeout: 12))  // iOS does not leave much to a widget
    }

    /// What this device has on its screen. Null: no conversation.
    public func show(_ conversation: String?) async throws {
        _ = try await call(.put, "/shown", body: ["conversation": conversation])
    }

    /// Its access ends at once.
    public func removeDevice(_ id: String) async throws {
        _ = try await call(.delete, "/devices/\(id)")
    }
}
