import Foundation

/// The rights of an agent, in the order of the screen.
public enum Right: String, CaseIterable, Sendable {
    case terminal, web, memory
    case memoryWrite = "memory_write", ownMemory = "own_memory"
    case phone, autonomous, delegate
}

extension Backend {
    /// All but the first two are Suba's own: they do not depend on the CLI.
    public func canWithhold(_ right: Right) -> Bool {
        switch right {
        case .terminal, .web: withholds.contains(right.rawValue)
        case .memory, .memoryWrite, .ownMemory, .phone, .autonomous, .delegate: true
        }
    }
}

/// An agent on the screen that makes or changes it. `changes` is what the server has to be told.
public struct AgentDraft: Equatable, Sendable {
    public var name = ""
    public var description = ""
    /// Null: the server has not given them yet.
    public var instructions: String?
    public var symbol = "sparkle"
    public var color = "#2563c9"
    public private(set) var backend: String
    /// By CLI. Another conversation may use another one.
    private var models: [String: String] = [:]
    public var effort: String?
    public var folder = ""
    public var voice: String?
    public var rights: Set<Right> = [.web, .memory, .memoryWrite]
    /// An older server has one right for the memory: to read it and to write in it.
    public let splitsMemory: Bool
    /// An older server knows no sub-agent.
    public let hasSubAgents: Bool
    /// Its instructions are the first message of each of its conversations, and it is given nothing of Suba. Null: the server is too old for it.
    /// It is chosen for a new agent, for good.
    public private(set) var neutral: Bool?
    /// What it had before it was made neutral, in case the user thinks again.
    private var usualRights: Set<Right>?
    public var subaTools = false
    public var secrets: Set<String> = []
    /// Null: the server is too old for it.
    public var suba: Bool?
    /// Null: all those of the server.
    public var mcpServers: Set<String>?
    /// Null: all those of the server.
    public var skills: Set<String>?

    /// A new one.
    public init(backend: String, splitsMemory: Bool, hasSubAgents: Bool = false, suba: Bool? = nil, neutral: Bool? = nil) {
        self.backend = backend
        self.splitsMemory = splitsMemory
        self.hasSubAgents = hasSubAgents
        self.suba = suba
        self.neutral = neutral
        instructions = ""
    }

    public init(_ agent: Agent) {
        name = agent.name
        description = agent.description
        instructions = agent.instructions?.trimmingCharacters(in: .whitespacesAndNewlines)
        symbol = agent.avatar.symbol ?? symbol
        color = agent.avatar.color ?? color
        backend = agent.backend
        models = agent.models
        effort = agent.effort
        folder = agent.folder ?? ""
        voice = agent.voice
        rights = Set(Right.allCases.filter(agent.has))
        splitsMemory = agent.memoryWrite != nil
        hasSubAgents = agent.delegate != nil
        secrets = Set(agent.secrets)
        suba = agent.suba
        neutral = agent.neutral
        subaTools = agent.subaTools ?? false
        mcpServers = agent.mcpServers.map(Set.init)
        skills = agent.skills.map(Set.init)
    }

    /// Null: the CLI's own choice.
    public var model: String? {
        get { models[backend] }
        set { models[backend] = newValue }
    }

    public var isNeutral: Bool { neutral == true }

    /// A neutral one works with the tools of its CLI, and has nothing else: it gets them all, until the user says otherwise.
    public mutating func become(neutral isNeutral: Bool) {
        guard neutral != nil, isNeutral != self.isNeutral else { return }
        neutral = isNeutral
        if isNeutral {
            usualRights = rights
            rights.formUnion([.terminal, .web])
        } else if let usualRights {
            (rights, self.usualRights) = (usualRights, nil)
        }
    }

    /// A model belongs to its CLI: it is forgotten.
    public mutating func choose(backend: String) {
        guard backend != self.backend else { return }
        model = nil
        self.backend = backend
        model = nil
    }

    /// It writes in one memory at most, and only in what it reads. A choice that is out of sight is kept, to come back with it.
    public var visibleRights: [Right] {
        guard !isNeutral else { return [.terminal, .web] }
        return Right.allCases.filter { right in
            switch right {
            case .memoryWrite: splitsMemory && rights.contains(.memory)
            case .ownMemory: splitsMemory && !writesMemory
            case .delegate: hasSubAgents
            default: true
            }
        }
    }

    private var writesMemory: Bool { rights.isSuperset(of: [.memory, .memoryWrite]) }

    /// One switch of a list where null is all of them, those to come included: ticking the last one that was off says so
    /// again. `listed`: null as long as the server has not said them.
    public static func ticking(_ chosen: Set<String>?, _ name: String, isOn: Bool, listed: [String]?) -> Set<String>? {
        var names = chosen ?? Set(listed ?? [])
        guard isOn else {
            names.remove(name)
            return names
        }
        names.insert(name)
        return chosen == nil || listed.map(names.isSuperset) == true ? nil : names
    }

    /// A neutral one cannot begin without its first message. Null: it is still to come from the server, which has one.
    public var isComplete: Bool { !name.trimmed.isEmpty && !(isNeutral && instructions?.trimmed.isEmpty == true) }

    /// What differs from `base`, or everything for a new agent. `listed`: the skills of the server, which refuses the name of
    /// one that is gone.
    public func changes(from base: AgentDraft?, listed: [Skill]? = nil) -> AgentChanges {
        var changes = AgentChanges()
        func differs(_ field: (AgentDraft) -> some Equatable) -> Bool { base.map { field($0) != field(self) } ?? true }
        if differs(\.name.trimmed) { changes.name = name.trimmed }
        if differs(\.description.trimmed) { changes.description = description.trimmed }
        // An agent without any gets the server's.
        if let instructions = instructions?.trimmed, differs(\.instructions?.trimmed), base != nil || !instructions.isEmpty {
            changes.instructions = instructions
        }
        if differs(\.symbol) || differs(\.color) { changes.avatar = .init(symbol: symbol, color: color) }
        if differs(\.backend) { changes.backend = backend }
        if differs(\.models) { changes.models = models }
        if differs(\.effort) { changes.effort = .some(effort) }
        if differs(\.folder.trimmed) { changes.folder = .some(folder.trimmed.isEmpty ? nil : folder.trimmed) }
        if differs(\.voice) { changes.voice = .some(voice) }
        for right in Right.allCases where differs({ $0.rights.contains(right) }) { changes.set(right, rights.contains(right)) }
        // `memory` alone sets both. An old server refuses these fields.
        changes.memoryWrite = splitsMemory && (differs(\.writesMemory) || changes.memory != nil) ? writesMemory : nil
        if !splitsMemory { changes.ownMemory = nil }
        if !hasSubAgents { changes.delegate = nil }
        if differs(\.secrets) { changes.secrets = secrets.sorted() }
        if differs(\.suba) { changes.suba = suba }
        if base == nil { changes.neutral = neutral }
        if neutral != nil, differs(\.subaTools) { changes.subaTools = subaTools }
        if differs(\.mcpServers) { changes.mcpServers = .some(mcpServers?.sorted()) }
        // An old server refuses a field that it does not know.
        if differs(\.skills), base != nil || skills != nil {
            changes.skills = .some(skills?.filter { name in listed?.contains { $0.name == name } != false }.sorted())
        }
        return changes
    }
}

extension AgentChanges {
    /// One tool more or less, in a list where null is all of `listed`. Names that are not there any more are left out.
    public static func names(_ names: [String]?, _ name: String, isOn: Bool, listed: [String]) -> [String] {
        let others = listed.filter { $0 != name && names?.contains($0) != false }
        return isOn ? (others + [name]).sorted() : others
    }
}

extension Agent {
    public func has(_ right: Right) -> Bool {
        switch right {
        case .terminal: terminal
        case .web: web
        case .memory: memory
        case .memoryWrite: memoryWrite ?? memory
        case .ownMemory: ownMemory ?? false
        case .phone: phone
        case .autonomous: autonomous
        case .delegate: delegate ?? false
        }
    }
}

extension AgentChanges {
    fileprivate mutating func set(_ right: Right, _ value: Bool) {
        switch right {
        case .terminal: terminal = value
        case .web: web = value
        case .memory: memory = value
        case .memoryWrite: memoryWrite = value
        case .ownMemory: ownMemory = value
        case .phone: phone = value
        case .autonomous: autonomous = value
        case .delegate: delegate = value
        }
    }
}
