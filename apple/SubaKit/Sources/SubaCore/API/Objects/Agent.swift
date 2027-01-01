import Foundation

public struct Agent: Codable, Identifiable, Equatable, Sendable {
    public struct Avatar: Codable, Equatable, Sendable {
        /// The name of an SF Symbol.
        public var symbol: String?
        /// `#0f766e`.
        public var color: String?

        public init(symbol: String?, color: String?) {
            self.symbol = symbol
            self.color = color
        }
    }

    public var id: String
    public var rev: Int
    /// The first one that is not neutral is the default agent.
    public var position: Int
    public var name: String
    public var description: String
    public var avatar: Avatar
    public var backend: String
    /// By backend.
    public var models: [String: String]
    public var effort: String?
    public var folder: String?
    public var voice: String?
    public var terminal: Bool
    public var web: Bool
    /// It reads the general one. On an older server, it writes there too.
    public var memory: Bool
    /// Null: the server is older than the two rights below.
    public var memoryWrite: Bool?
    /// Used only while it does not write in the general one.
    public var ownMemory: Bool?
    public var phone: Bool
    public var autonomous: Bool
    /// It acts on Suba itself. Null: the server is too old for that.
    public var suba: Bool?
    /// It gives missions to sub-agents. Null: the server is too old for that.
    public var delegate: Bool?
    /// It is given nothing of Suba. Its instructions are the first message of each of its conversations. Null: the server is too old for that.
    public var neutral: Bool?
    /// Of a neutral one: it has the tools of Suba that talk to the user.
    public var subaTools: Bool?
    public var secrets: [String]
    /// Null: all those of the server.
    public var mcpServers: [String]?
    /// Null: all of them, and those to come. One that was deleted stays there.
    public var skills: [String]?
    /// Only from `GET /agents/{id}`.
    public var instructions: String?

    public var isNeutral: Bool { neutral == true }

    /// The neutral ones last: they are apart in every list, and the first of all is the default agent.
    static func ordered(_ agents: [Agent]) -> [Agent] { agents.filter { !$0.isNeutral } + agents.filter(\.isNeutral) }

    /// The place to ask of the server for `moved`, once it was dropped among those of its kind, whose order is now `group`: its own list
    /// may have others in between. Null: it is alone.
    public static func place(of moved: String, in group: [String], among agents: [Agent]) -> Int? {
        let others = agents.sorted { $0.position < $1.position }.map(\.id).filter { $0 != moved }
        guard let index = group.firstIndex(of: moved) else { return nil }
        if index + 1 < group.count { return others.firstIndex(of: group[index + 1]) }
        return index > 0 ? others.firstIndex(of: group[index - 1]).map { $0 + 1 } : nil
    }
}

/// What `POST /agents` and `PATCH /agents/{id}` take. Only the fields that are set are sent; `.some(nil)` empties one.
public struct AgentChanges: Encodable, Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var avatar: Agent.Avatar?
    public var backend: String?
    public var models: [String: String]?
    public var effort: String??
    public var folder: String??
    public var voice: String??
    public var terminal: Bool?
    public var web: Bool?
    public var memory: Bool?
    public var memoryWrite: Bool?
    public var ownMemory: Bool?
    public var phone: Bool?
    public var autonomous: Bool?
    public var suba: Bool?
    public var delegate: Bool?
    public var neutral: Bool?
    public var subaTools: Bool?
    public var secrets: [String]?
    public var mcpServers: [String]??
    /// Only names that `GET /skills` gives: the server refuses the others.
    public var skills: [String]??
    public var instructions: String?
    /// A place in the list, from 0.
    public var position: Int?

    public init() {}
}
