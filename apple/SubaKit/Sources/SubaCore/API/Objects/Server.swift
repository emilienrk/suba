import Foundation
import Network

public struct Device: Codable, Identifiable, Equatable, Sendable {
    /// What it wants to hear about.
    public struct Choices: Codable, Equatable, Sendable {
        public var answers: Bool
        public var questions: Bool
        public var failures: Bool
        public var tasks: Bool
        /// Nothing of what is said, only that something was.
        public var hide: Bool

        public init(from decoder: Decoder) throws {  // the server only keeps what was chosen
            let container = try decoder.container(keyedBy: CodingKeys.self)
            answers = try container.decodeIfPresent(Bool.self, forKey: .answers) ?? true
            questions = try container.decodeIfPresent(Bool.self, forKey: .questions) ?? true
            failures = try container.decodeIfPresent(Bool.self, forKey: .failures) ?? true
            tasks = try container.decodeIfPresent(Bool.self, forKey: .tasks) ?? true
            hide = try container.decodeIfPresent(Bool.self, forKey: .hide) ?? false
        }
    }

    public var id: String
    public var rev: Int
    public var name: String
    public var createdAt: Date
    public var seenAt: Date
    /// The server has Apple's token.
    public var push: Bool
    public var notify: Choices
}

/// What `PATCH /devices/{id}` takes.
public struct DeviceChanges: Encodable, Equatable, Sendable {
    public struct Push: Encodable, Equatable, Sendable {
        public enum Environment: String, Encodable, Sendable { case production, development }

        public var token: String
        public var environment: Environment

        public init(token: String, environment: Environment) {
            self.token = token
            self.environment = environment
        }
    }

    public var name: String?
    public var push: Push?
    /// All of them: the server replaces what it had.
    public var notify: Device.Choices?

    public init(name: String? = nil, push: Push? = nil, notify: Device.Choices? = nil) {
        self.name = name
        self.push = push
        self.notify = notify
    }
}

public struct ServerSettings: Codable, Equatable, Sendable {
    /// Null: never.
    public var archiveAfterDays: Int?
    /// Null: the server is too old to keep them. Empty: nothing was ever chosen.
    public var modelChoices: ModelChoices?
}

/// One of the CLIs.
public struct Backend: Codable, Identifiable, Equatable, Sendable {
    public enum Problem: String, Word {
        case none = "", outdated, login, unknown
        case notInstalled = "not_installed"
    }

    public struct Model: Codable, Identifiable, Equatable, Sendable {
        public enum Payment: String, Word { case key, account, subscription, free, unknown }

        public var id: String
        /// Alone, it may not be enough to tell it from another one: see `fullName`.
        public var label: String
        // Only from an engine that works with several providers. Null: it does not say it, or the server is too old.
        /// As its provider calls it.
        public var name: String?
        /// The name of its provider.
        public var provider: String?
        public var payment: Payment?
    }

    public var name: String
    public var label: String
    public var installed: Bool
    public var version: String
    public var problem: Problem
    /// What the CLI says of its problem.
    public var detail: String?
    public var models: [Model]
    /// From the lightest: `none`, `low`, `medium`, `high`, `xhigh`, `max`.
    public var efforts: [String]
    /// The rights that it can be deprived of, among those of an agent.
    public var withholds: [String]
    /// The kinds of accounts that it can sign in with.
    public var accounts: [String]
    /// It also works with the keys of several providers. Null: the server is too old to change them.
    public var providers: Bool?

    public var id: String { name }

    /// It can answer: installed, and signed in.
    public var isReady: Bool { installed && (problem == .none || problem == .outdated) }
}

/// An attempt to sign a CLI in.
public struct Login: Codable, Equatable, Sendable {
    public enum Status: String, Word { case starting, waiting, checking, done, failed, cancelled, unknown }

    public var status: Status
    public var link: String
    /// To enter on the page.
    public var code: String
    /// It is the page that gives a code, to send back.
    public var takesCode: Bool
    public var problem: String
}

public struct Command: Codable, Identifiable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var skill: Bool

    public init(name: String, description: String, skill: Bool) {
        (self.name, self.description, self.skill) = (name, description, skill)
    }

    public var id: String { name }
}

public enum SecretKind: String, Codable, CaseIterable, Sendable {
    case variable, text, file
}

/// The name of a secret, and the agents that get it. The values never come back.
public struct SecretName: Codable, Identifiable, Equatable, Sendable {
    public var kind: SecretKind?
    public var name: String
    public var agents: [String]

    public var id: String { name }
}

/// A procedure of `workspace/skills`, for all the agents.
public struct Skill: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    public var description: String

    public var id: String { name }
}

/// An MCP server of `config.yaml`, or one that an agent added: neither its address nor what opens it.
public struct MCPServer: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    /// The CLIs that get it. Null: all of them.
    public var backends: [String]?

    public var id: String { name }

    public func works(with backend: String) -> Bool { backends?.contains(backend) != false }
}

extension Agent {
    /// Without the terminal, it has none at all.
    public func uses(_ skill: Skill) -> Bool { terminal && skills?.contains(skill.name) != false }
    public func uses(_ server: MCPServer) -> Bool { server.works(with: backend) && mcpServers?.contains(server.name) != false }
}

public struct Usage: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        public var label: String
        /// Percent.
        public var used: Double
        public var resetsAt: Date?
    }

    public struct Subscription: Codable, Identifiable, Equatable, Sendable {
        public var name: String
        public var label: String
        /// When this was said. Null: never.
        public var at: Date?
        public var windows: [Window]

        public var id: String { name }
    }

    /// A new statement is on its way: ask again in a few seconds.
    public var refreshing: Bool
    public var backends: [Subscription]
}

public struct Memory: Codable, Equatable, Sendable {
    public struct Fact: Codable, Equatable, Sendable {
        public var text: String
        /// The user's words that it comes from, one a line. Empty when it was written by hand.
        public var quotes: String
    }

    public struct Document: Codable, Identifiable, Equatable, Sendable {
        public var name: String
        public var text: String
        public var facts: [Fact]

        public var id: String { name }
    }

    public struct Change: Codable, Identifiable, Equatable, Sendable {
        public var id: String
        public var date: String
        public var file: String
        public var before: String
        public var after: String
        public var quotes: String
    }

    /// What an agent keeps for itself.
    public struct Own: Codable, Identifiable, Equatable, Sendable {
        /// That of the agent.
        public var id: String
        public var files: [Document]
        public var changes: [Change]
    }

    /// The general one.
    public var files: [Document]
    /// The latest first.
    public var changes: [Change]
    /// Only the agents that write in their own. Null: the server is too old for that.
    public var agents: [Own]?
}

public struct ServerVoice: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// `fr-FR`.
    public var language: String
}

public struct ServerStatus: Codable, Equatable, Sendable {
    public struct Update: Codable, Equatable, Sendable {
        public struct Result: Codable, Equatable, Sendable {
            public enum Problem: String, Word { case none = "", outdated, failed, silent, broken, unknown }

            public var name: String
            public var before: String
            public var after: String
            public var problem: Problem
            public var detail: String
        }

        public var running: Bool
        public var results: [Result]
        // Null: the server is too old to say it.
        /// The names of what is updated, in order.
        public var steps: [String]?
        /// The present one, or `waiting` for the agents, then `restarting`. Empty when nothing is under way.
        public var step: String?
        /// When the last one ended.
        public var at: Date?

        public var isUnderWay: Bool { running || step?.isEmpty == false }
    }

    public struct Check: Codable, Equatable, Sendable {
        public enum Level: String, Word { case ok, warning, problem, unknown }

        public var level: Level
        public var text: String
    }

    public var version: String
    // Bytes.
    public var files: Int
    public var database: Int
    public var free: Int
    public var update: Update
    /// Only when they were asked for.
    public var checks: [Check]?
}

/// A result of `GET /search`, or of the search in the iPhone: a conversation by its title, or one of its messages.
public struct Found: Codable, Identifiable, Equatable, Sendable {
    public var conversation: String
    public var title: String
    public var at: Date
    public var locked: Bool
    public var message: String?
    /// Empty for a locked conversation.
    public var extract: String
    /// To ask for the next results.
    public var n: Int
    /// Of a message that was copied with its conversation: the original.
    public var source: String?

    public var id: String { message ?? conversation }
    /// The same for a message and its copies.
    public var original: String { source ?? id }
}

/// What a CLI that works with several providers can use, such as opencode.
public struct Providers: Codable, Equatable, Sendable {
    public struct Connection: Codable, Hashable, Sendable {
        /// `server`: chosen on the server itself, where it has to be changed.
        public enum Kind: String, Word { case key, account, server, unknown }

        /// Empty for `server`.
        public var id: String
        public var provider: String
        public var name: String
        public var kind: Kind
        public var label: String
        /// The one that serves, among those of its provider.
        public var active: Bool
    }

    /// A provider that a key can be given to.
    public struct Choice: Codable, Identifiable, Hashable, Sendable {
        /// What its key has to come with.
        public struct Field: Codable, Identifiable, Hashable, Sendable {
            public var key: String
            public var title: String
            public var placeholder: String

            public var id: String { key }
        }

        public var id: String
        public var name: String
        public var fields: [Field]

        /// What people call it, when opencode does not.
        public var alias: String? { id == "opencode" ? "Zen" : nil }

        public func accepts(_ key: String, _ answers: [String: String]) -> Bool {
            ([key] + fields.map { answers[$0.key] ?? "" }).allSatisfy { $0.contains { !$0.isWhitespace } }
        }
    }

    /// One with an address of its own, that the user added here.
    public struct Added: Codable, Identifiable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var url: String
        public var models: [String]
        public var hasKey: Bool
    }

    public var connected: [Connection]
    public var available: [Choice]
    public var added: [Added]

    /// What goes to this address could be read on its way: it is not encrypted, and it leaves the local network.
    public static func isExposed(_ address: String) -> Bool {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "http",
              let host = url.host()?.lowercased().trimmingCharacters(in: ["[", "]"]), !host.isEmpty else { return false }
        if host == "localhost" || [".localhost", ".local"].contains(where: host.hasSuffix) { return false }
        if let six = IPv6Address(host) { return !(six.isLoopback || six.isLinkLocal || six.isUniqueLocal) }
        guard let four = IPv4Address(host)?.rawValue else { return true }
        return switch (four[0], four[1]) {
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): false
        default: true
        }
    }

    /// Those of this name, a whole word before a part of one: « go » is for OpenCode Go before Google.
    public func search(_ text: String) -> [Choice] {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return available }
        func rank(_ choice: Choice) -> Int? {
            let names = [choice.name, choice.id, choice.alias ?? ""]
            guard names.contains(where: { $0.localizedStandardContains(text) }) else { return nil }
            let words = names.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }
            return words.contains { $0.localizedCaseInsensitiveCompare(text) == .orderedSame } ? 0 : 1
        }
        let found = available.map { ($0, rank($0)) }
        return [0, 1].flatMap { level in found.filter { $0.1 == level }.map(\.0) }
    }

    private func all(of provider: String) -> [Connection] { connected.filter { $0.provider == provider } }

    public func isAlone(_ connection: Connection) -> Bool { all(of: connection.provider).count == 1 }

    public func hasKey(_ provider: String) -> Bool { all(of: provider).contains { $0.kind == .key } }

    public func accountServes(_ provider: String) -> Bool { all(of: provider).contains { $0.kind == .account && $0.active } }

    /// What serves once this one is gone: the server gives them in this order.
    public func next(after connection: Connection) -> Connection? { all(of: connection.provider).first { $0.id != connection.id } }
}
