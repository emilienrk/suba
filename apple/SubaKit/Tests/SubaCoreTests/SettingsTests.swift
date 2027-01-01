import Foundation
import Testing
@testable import SubaCore

@Suite struct SettingsTests {
    private func agent(_ more: String = "") throws -> Agent {
        try Wire.decode(from: Data("""
            {"id": "coach", "rev": 1, "position": 1, "name": "Coach", "description": "Séances", "avatar": {}, "backend": "claude",
             "models": {"claude": "opus", "agy": "gemini"}, "effort": null, "folder": null, "voice": null, "terminal": true, "web": true,
             "memory": true, "phone": false, "autonomous": false, "secrets": ["B", "A"], "mcp_servers": null, "instructions": "Bref.\\n"\(more)}
            """.utf8))
    }

    private func json(_ changes: AgentChanges) throws -> String { String(decoding: try Wire.encode(changes), as: UTF8.self) }

    @Test func onlyWhatWasChangedInAnAgent() throws {
        let base = try AgentDraft(agent())
        var draft = base
        #expect(try json(draft.changes(from: base)) == "{}")
        draft.name = " Coach "
        #expect(try json(draft.changes(from: base)) == "{}")
        draft.model = "sonnet"
        #expect(try json(draft.changes(from: base)) == #"{"models":{"agy":"gemini","claude":"sonnet"}}"#)
        draft.choose(backend: "agy")
        #expect(draft.model == nil)
        draft.rights.remove(.terminal)
        #expect(try json(draft.changes(from: base)) == #"{"backend":"agy","models":{},"terminal":false}"#)
        draft = base
        (draft.effort, draft.folder, draft.mcpServers, draft.secrets) = ("high", " ~/projets ", [], ["B"])
        #expect(try json(draft.changes(from: base)) == #"{"effort":"high","folder":"~/projets","mcp_servers":[],"secrets":["B"]}"#)
        #expect(try json(base.changes(from: draft)) == #"{"effort":null,"folder":null,"mcp_servers":null,"secrets":["A","B"]}"#)
    }

    @Test func aNewAgentHasNoTerminal() throws {
        var draft = AgentDraft(backend: "claude", splitsMemory: true)
        #expect(!draft.isComplete)
        draft.name = "Coach"
        #expect(draft.isComplete)
        let changes = draft.changes(from: nil)
        #expect(changes.terminal == false && changes.web == true && changes.memory == true && changes.phone == false && changes.autonomous == false)
        #expect(changes.name == "Coach" && changes.backend == "claude" && changes.instructions == nil && changes.mcpServers == .some(nil))
    }

    /// An agent may have written its memory in Markdown.
    @Test func aFactWithoutItsMarks() {
        let lines = ["- Time zone: Europe/Paris", "## How to work", "-5 °C, c’est froid", "Vit à Lyon"]
        #expect(lines.map(Memory.Fact.words) == ["Time zone: Europe/Paris", "How to work", "-5 °C, c’est froid", "Vit à Lyon"])
    }

    @Test func whereAnAgentWrites() throws {
        let base = try AgentDraft(agent(#", "memory_write": true, "own_memory": false"#))
        var draft = base
        #expect(draft.visibleRights == [.terminal, .web, .memory, .memoryWrite, .phone, .autonomous])
        draft.rights.remove(.memoryWrite)
        #expect(draft.visibleRights == [.terminal, .web, .memory, .memoryWrite, .ownMemory, .phone, .autonomous])
        #expect(try json(draft.changes(from: base)) == #"{"memory_write":false}"#)
        #expect(try json(base.changes(from: draft)) == #"{"memory_write":true}"#)
        draft = base
        draft.rights.remove(.memory)
        #expect(draft.visibleRights == [.terminal, .web, .memory, .ownMemory, .phone, .autonomous])
        #expect(try json(draft.changes(from: base)) == #"{"memory":false,"memory_write":false}"#)
        draft.rights.insert(.ownMemory)
        #expect(try json(draft.changes(from: base)) == #"{"memory":false,"memory_write":false,"own_memory":true}"#)

        // The server turns both on for `memory` alone.
        let closed = AgentDraft(try Wire.decode(from: Data(String(decoding: Wire.encode(agent(#", "memory_write": false, "own_memory": true"#)), as: UTF8.self)
            .replacing(#""memory":true"#, with: #""memory":false"#).utf8)))
        draft = closed
        draft.rights.insert(.memory)
        #expect(try json(draft.changes(from: closed)) == #"{"memory":true,"memory_write":false}"#)
    }

    /// It has one switch, and refuses the fields that it does not know.
    @Test func theMemoryOfAnOlderServer() throws {
        let base = try AgentDraft(agent())
        var draft = base
        draft.rights.remove(.memory)
        #expect(draft.visibleRights == [.terminal, .web, .memory, .phone, .autonomous])
        #expect(try json(draft.changes(from: base)) == #"{"memory":false}"#)
        let new = AgentDraft(backend: "claude", splitsMemory: false).changes(from: nil)
        #expect(new.memory == true && new.memoryWrite == nil && new.ownMemory == nil)
        let changes = AgentDraft(backend: "claude", splitsMemory: true).changes(from: nil)
        #expect(changes.memoryWrite == true && changes.ownMemory == false)
    }

    /// It has nothing to do with the list of the other servers, and an old server refuses it.
    @Test func theRightToRunSuba() throws {
        #expect(try agent().suba == nil && AgentDraft(agent()).suba == nil)
        let base = try AgentDraft(agent(#", "suba": false"#))
        var draft = base
        #expect(base.suba == false && draft.mcpServers == nil)
        draft.suba = true
        #expect(try json(draft.changes(from: base)) == #"{"suba":true}"#)
        #expect(AgentDraft(backend: "claude", splitsMemory: true).changes(from: nil).suba == nil)
        #expect(AgentDraft(backend: "claude", splitsMemory: true, suba: false).changes(from: nil).suba == false)
    }

    /// An old server refuses it.
    @Test func theRightToSubAgents() throws {
        #expect(try !AgentDraft(agent()).visibleRights.contains(.delegate))
        let base = try AgentDraft(agent(#", "delegate": false"#))
        var draft = base
        #expect(base.visibleRights.last == .delegate && !base.rights.contains(.delegate))
        draft.rights.insert(.delegate)
        #expect(try json(draft.changes(from: base)) == #"{"delegate":true}"#)
        #expect(AgentDraft(backend: "claude", splitsMemory: true).changes(from: nil).delegate == nil)
        #expect(AgentDraft(backend: "claude", splitsMemory: true, hasSubAgents: true).changes(from: nil).delegate == false)
    }

    /// An old server refuses these fields.
    @Test func aNeutralAgent() throws {
        #expect(try AgentDraft(agent()).neutral == nil)
        var old = AgentDraft(backend: "claude", splitsMemory: true)
        old.become(neutral: true)
        #expect(!old.isNeutral && old.changes(from: nil).neutral == nil && old.changes(from: nil).subaTools == nil)

        var draft = AgentDraft(backend: "opencode", splitsMemory: true, neutral: false)
        draft.name = "Rimes"
        #expect(draft.isComplete && draft.changes(from: nil).neutral == false)
        let new = draft
        draft.become(neutral: true)
        #expect(!draft.isComplete)  // without its first message
        draft.instructions = "Réponds en vers."
        let changes = draft.changes(from: nil)
        #expect(draft.isComplete && draft.visibleRights == [.terminal, .web])
        #expect(changes.neutral == true && changes.subaTools == false && changes.terminal == true && changes.web == true)
        // The user thinks again: nothing of it is left.
        draft = new
        draft.rights.remove(.web)
        let before = draft
        draft.become(neutral: true)
        #expect(draft.rights.isSuperset(of: [.terminal, .web]))
        draft.become(neutral: false)
        #expect(draft == before)

        let base = try AgentDraft(agent(#", "neutral": true, "suba_tools": false"#))
        draft = base
        draft.subaTools = true
        #expect(try json(draft.changes(from: base)) == #"{"suba_tools":true}"#)
    }

    @Test func theInstructionsThatHaveNotComeAreNotErased() throws {
        var unknown = try agent()
        unknown.instructions = nil
        let base = AgentDraft(unknown)
        var draft = base
        draft.name = "Autre"
        #expect(try json(draft.changes(from: base)) == #"{"name":"Autre"}"#)
    }

    @Test func serversForSomeEngines() throws {
        let servers = try Wire.decode([MCPServer].self, from: Data(#"[{"name": "mail", "backends": ["claude"]}, {"name": "files", "backends": null}]"#.utf8))
        #expect(servers == [.init(name: "mail", backends: ["claude"]), .init(name: "files", backends: nil)])
    }

    /// Null is all of them. The name of a deleted one is refused: it is not sent back.
    @Test func skillsOfAnAgent() throws {
        #expect(try agent().skills == nil && agent(#", "skills": null"#).skills == nil)
        let listed = ["backup", "notes"].map { Skill(name: $0, description: "") }
        let base = try AgentDraft(agent(#", "skills": ["backup", "gone"]"#))
        var draft = base
        #expect(try json(draft.changes(from: base, listed: listed)) == "{}")
        draft.skills?.insert("notes")
        #expect(try json(draft.changes(from: base, listed: listed)) == #"{"skills":["backup","notes"]}"#)
        draft.skills = nil
        #expect(try json(draft.changes(from: base, listed: listed)) == #"{"skills":null}"#)
        #expect(AgentDraft(backend: "claude", splitsMemory: true).changes(from: nil).skills == nil, "an old server refuses the field")
        draft = AgentDraft(backend: "claude", splitsMemory: true)
        draft.skills = []
        #expect(draft.changes(from: nil, listed: listed).skills == .some([]))
    }

    @Test func whoUsesATool() throws {
        let backup = Skill(name: "backup", description: ""), mail = MCPServer(name: "mail", backends: ["claude"])
        var one = try agent()
        #expect(one.uses(backup) && one.uses(mail))
        (one.skills, one.mcpServers) = (["notes"], [])
        #expect(!one.uses(backup) && !one.uses(mail))
        (one.skills, one.mcpServers, one.terminal, one.backend) = (nil, nil, false, "codex")
        #expect(!one.uses(backup) && !one.uses(mail) && one.uses(MCPServer(name: "files", backends: nil)))
    }

    @Test func oneToolMoreOrLess() {
        let listed = ["a", "b", "c"]
        #expect(AgentChanges.names(nil, "b", isOn: false, listed: listed) == ["a", "c"])
        #expect(AgentChanges.names(["gone", "c"], "a", isOn: true, listed: listed) == ["a", "c"])
        #expect(AgentChanges.names(["a"], "a", isOn: false, listed: listed) == [])
        #expect(AgentDraft.ticking(nil, "b", isOn: false, listed: listed) == ["a", "c"])
        #expect(AgentDraft.ticking(["a", "c"], "b", isOn: true, listed: listed) == nil)
        #expect(AgentDraft.ticking(["a"], "b", isOn: true, listed: listed) == ["a", "b"])
        #expect(AgentDraft.ticking(["a"], "b", isOn: true, listed: nil) == ["a", "b"])
        #expect(AgentDraft.ticking(["a", "b", "c", "gone"], "gone", isOn: false, listed: listed) == ["a", "b", "c"])
    }

    @Test func facts() {
        func file(_ text: String) -> Memory.Document {
            .init(name: "USER.md", text: text, facts: text.split(separator: "\n").map { .init(text: String($0), quotes: "") })
        }
        let new = file("Nothing is known about the user yet.\n")
        #expect(new.known.isEmpty && new.text(replacing: nil, with: "Parle français") == "Parle français")
        let two = file("Parle français\n\nAime le thé\n")
        #expect(two.known.count == 2)
        #expect(two.text(replacing: nil, with: "A un chat") == "Parle français\n\nAime le thé\nA un chat")
        #expect(two.text(replacing: "Aime le thé", with: "Aime le café") == "Parle français\n\nAime le café")
        #expect(two.text(replacing: "Parle français", with: nil) == "\nAime le thé")
        #expect(two.text(replacing: "Aime le café", with: "x") == nil)
    }

    @Test func everyChangeOfTheMemories() throws {
        func changes(_ days: ClosedRange<Int>) -> String {
            days.reversed().map { #"{"id": "\#($0)", "date": "2026-12-\#($0) 03:00 CET", "file": "x", "before": "a\nb", "after": "", "quotes": "", "position": 0}"# }
                .joined(separator: ",")
        }
        let memory: Memory = try Wire.decode(from: Data("""
            {"files": [], "changes": [\(changes(10...21))], "agents": [{"id": "coach", "files": [], "changes": [\(changes(22...23))]}]}
            """.utf8))
        #expect(memory.history.map(\.change.id) == (10...23).reversed().map(String.init))
        #expect(memory.history.prefix(3).map(\.agent) == ["coach", "coach", nil])
    }

    @Test func whatTheAgentsConsumed() throws {
        func row(_ day: String, _ agent: String, _ input: Int, estimated: Bool = false) -> String {
            #"{"day": "\#(day)", "agent": "\#(agent)", "backend": "claude", "model": "opus", "input": \#(input), "output": 10, "cache_read": 5000, "cache_write": 100, "estimated": \#(estimated)}"#
        }
        let history: UsageHistory = try Wire.decode(from: Data("""
            {"today": "2026-03-30", "rows": [\(row("2026-03-01", "coach", 7)), \(row("2026-03-28", "coach", 1)), \(row("2026-03-30", "", 900)),
            \(row("2026-03-30", "coach", 2, estimated: true)), \(row("2026-03-30", "assistant", 113))]}
            """.utf8))
        let week = history.last(7)  // with the night when the clocks go forward
        #expect(week.days == (24...30).map { "2026-03-\($0)" })
        #expect(week.amounts.map(\.fresh) == [0, 0, 0, 0, 111, 0, 1345])
        #expect(week.agents.map(\.id) == ["", "assistant", "coach"] && week.agents.map(\.amount.fresh) == [1010, 223, 223])
        #expect(week.agents.map(\.amount.isEstimated) == [false, false, true])
        #expect(week.total == .init(input: 1416, output: 40, cacheRead: 20000, isEstimated: true))
        let month = history.last(30)
        #expect(month.days.first == "2026-03-01" && month.amounts[0].fresh == 117 && month.total.output == 50)
    }

    @Test(arguments: [
        ("5 h", "5 heures"), ("week", "Semaine"), ("Gemini: weekly", "Gemini, semaine"), ("Go · 5 h", "Go, 5 heures"),
        ("Go · month", "Go, mois"), ("seven_day_opus", "Semaine, opus"), ("300 min", "300 min"),
    ])
    func windows(label: String, name: String) {
        #expect(Usage.Window(label: label, used: 1).name == name)
    }

    @Test(arguments: [
        ("Microsoft Denise Online (Natural) - French (France)", "Denise"),
        ("Microsoft VivienneMultilingual Online (Natural) - French (France)", "Vivienne, toutes les langues"),
        ("Google Aoede (female)", "Google Aoede, voix féminine"),
        ("Google Puck (male)", "Google Puck, voix masculine"),
        ("Une autre (3)", "Une autre (3)"),
    ])
    func voices(name: String, short: String) {
        #expect(ServerVoice(id: "any", name: name, language: "fr-FR").shortName == short)
    }

    @Test(arguments: [
        ("fr-FR-VivienneMultilingualNeural", "Vivienne"), ("fr-FR-DeniseNeural", "Denise"), ("zh-CN-liaoning-XiaobeiNeural", "Xiaobei"),
        ("fr-FR-Chirp3-HD-Aoede", "Google Aoede"), ("autre", "autre"),
    ])
    func voices(id: String, short: String) {
        #expect(ServerVoice.shortName(of: id) == short)
    }

    @Test func theAccountAndTheKeyOfAProvider() throws {
        let providers: Providers = try Wire.decode(from: Data("""
        {"connected": [
            {"id": "k", "provider": "openai", "name": "OpenAI", "kind": "key", "label": "OpenAI", "active": true},
            {"id": "a", "provider": "openai", "name": "OpenAI", "kind": "account", "label": "me", "active": false},
            {"id": "b", "provider": "xai", "name": "xAI", "kind": "account", "label": "me", "active": true},
            {"id": "", "provider": "later", "name": "Later", "kind": "something", "label": "", "active": true}],
         "available": [{"id": "litellm", "name": "LiteLLM", "fields": [{"key": "baseURL", "title": "URL", "placeholder": ""}]}], "added": []}
        """.utf8))
        let (key, account) = (providers.connected[0], providers.connected[1])
        #expect(providers.next(after: key) == account && !providers.accountServes("openai") && providers.accountServes("xai"))
        #expect(providers.hasKey("openai") && !providers.hasKey("xai") && providers.connected[3].kind == .unknown)
        let choice = providers.available[0]
        #expect(!choice.accepts("key", [:]) && !choice.accepts(" \n", ["baseURL": "http://a"]) && choice.accepts("key", ["baseURL": "http://a"]))
    }

    @Test(arguments: [("deepseek", ["DeepSeek"]), ("opencode", ["OpenCode", "OpenCode Go"]), (" Go ", ["OpenCode Go", "Gemini API key", "JoinGonka"]),
                      ("zen", ["OpenCode", "ZenMux"]), ("opencode go", ["OpenCode Go"]), ("nobody", [])])
    func searchingAProvider(text: String, names: [String]) {
        let known = [("deepseek", "DeepSeek"), ("google", "Gemini API key"), ("joingonka", "JoinGonka"), ("opencode", "OpenCode"), ("opencode-go", "OpenCode Go"), ("zenmux", "ZenMux")]
        let providers = Providers(connected: [], available: known.map { .init(id: $0.0, name: $0.1, fields: []) }, added: [])
        #expect(providers.search(text).map(\.name) == names && providers.search(" ").count == known.count)
    }

    @Test(arguments: ["http://localhost:1234/v1", "http://127.0.0.1/v1", "http://192.168.1.10:11434/v1", "http://10.0.0.2", "http://172.20.0.1", "http://mac.local:80",
                      "http://[::1]:80/v1", "http://[fd12::1]/v1", "http://[fe80::1]/v1", "https://models.example/v1", "models.example", ""])
    func anAddressThatIsSafe(address: String) { #expect(!Providers.isExposed(address)) }

    @Test(arguments: ["http://models.example/v1", " HTTP://8.8.8.8/v1", "http://172.32.0.1", "http://192.169.1.1", "http://local.example", "http://[2001:db8::1]/v1"])
    func anAddressThatIsNot(address: String) { #expect(Providers.isExposed(address)) }

    /// A server that does not know of them.
    @Test func anEngineOfAnOlderServer() throws {
        let engine: Backend = try Wire.decode(from: Data("""
        {"name": "opencode", "label": "opencode", "installed": true, "version": "2.6.0", "problem": "", "models": [], "efforts": [], "withholds": [], "accounts": []}
        """.utf8))
        #expect(engine.providers == nil)
    }
}
