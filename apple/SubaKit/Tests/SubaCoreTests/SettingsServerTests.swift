import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// What the settings ask of the real server.
@MainActor @Suite struct SettingsServerTests {
    private func connect() async throws -> (LaunchedServer, API) {
        let launched = try await launch()
        return (launched, API(try await pair(launched.server), shelf: .none))
    }

    @Test func aLogin() async throws {
        let (launched, api) = try await connect(), attempt = LoginAttempt("claude", api: api)
        try launched.server.set(mode: "logged-out")
        #expect(try await api.backends().first { $0.name == "claude" }?.problem == .login)
        #expect(await !attempt.resume())

        let first = Task { await attempt.start() }
        try await until("the link") { if case .waiting = attempt.stage { true } else { false } }
        try await attempt.give(code: "wrong")
        await first.value
        guard case .failed(let words?) = attempt.stage else { return #expect(Bool(false), "\(String(describing: attempt.stage))") }
        #expect(words.contains("wasn't accepted"))

        let second = Task { await attempt.start() }
        try await until("another link") { if case .waiting = attempt.stage { true } else { false } }
        second.cancel()  // the app is closed while the user is on the page
        let again = LoginAttempt("claude", api: api)
        let resumed = Task { await again.resume() }
        try await until("the same link") { if case .waiting(let login) = again.stage { login.takesCode && login.link.hasPrefix("https") } else { false } }
        try await again.give(code: " good#code ")
        #expect(await resumed.value && again.stage == .done)
        #expect(try await api.backends().first { $0.name == "claude" }?.problem == Backend.Problem.none)

        let given = LoginAttempt("codex", api: api)
        let third = Task { await given.start(account: "ChatGPT") }
        try await until("a code for the page") { if case .waiting(let login) = given.stage { !login.code.isEmpty && !login.takesCode } else { false } }
        await given.giveUp()
        await third.value
        #expect(given.stage == nil)
        await #expect(throws: APIError.self) { try await api.login("codex") }
    }

    /// A key that is added, replaced, then removed, and never comes back.
    @Test func theKeysOfAProvider() async throws {
        let (launched, api) = try await connect()
        defer { withExtendedLifetime(launched) {} }
        #expect(try await api.backends().map { $0.providers == true ? $0.name : "" }.contains("opencode"))
        let empty = try await api.providers(of: "opencode"), acme = try #require(empty.available.first { $0.id == "acme" })
        #expect(empty.connected.map(\.kind) == [.server] && !empty.hasKey("acme") && acme.fields.isEmpty)
        #expect(empty.available.first { $0.id == "litellm" }?.fields.map(\.key) == ["baseURL"])

        #expect(try await api.addKey("first", to: "acme", of: "opencode"))
        let added = try await api.providers(of: "opencode"), first = try #require(added.connected.first { $0.provider == "acme" })
        #expect(first.kind == .key && first.active && added.hasKey("acme") && added.isAlone(first) && added.next(after: first) == nil)
        try launched.server.set(mode: "delete-fails", of: "opencode")
        #expect(try await !api.addKey("second", to: "acme", of: "opencode", replacing: first.id))
        try launched.server.set(mode: "ok", of: "opencode")
        let both = try await api.providers(of: "opencode"), second = try #require(both.connected.first { $0.provider == "acme" && $0.active })
        #expect(second.id != first.id && !both.isAlone(second) && both.next(after: second)?.id == first.id)
        for connection in [first, second] { try await api.disconnect(connection.id, from: "opencode") }
        #expect(try await api.providers(of: "opencode") == empty)
        let refusal = await #expect(throws: APIError.self) { try await api.addKey("third", to: "nobody", of: "opencode") }
        #expect(refusal?.code == .notFound)
    }

    /// Its address gives no list here: the models are written by hand.
    @Test func aProviderWithItsOwnAddress() async throws {
        let (launched, api) = try await connect()
        defer { withExtendedLifetime(launched) {} }
        let refusal = await #expect(throws: APIError.self) { try await api.addProvider(name: "Maison", url: "http://127.0.0.1:9/v1", to: "opencode") }
        #expect(refusal?.code == .unreachable)
        try await api.addProvider(name: "Maison", url: "http://127.0.0.1:9/v1", models: ["llama3:8b"], key: "secret", to: "opencode")
        let made = try #require(try await api.providers(of: "opencode").added.first)
        #expect(made.id.hasPrefix("suba-maison-") && made.models == ["llama3:8b"] && made.hasKey && made.url == "http://127.0.0.1:9/v1")
        #expect(try await api.backends().first { $0.name == "opencode" }?.models.contains { $0.id == "\(made.id)/llama3:8b" } == true)
        #expect(try await api.changeProvider(made.id, name: "Bureau", url: made.url, models: ["b"], of: "opencode"))
        #expect(try await api.providers(of: "opencode").added.map(\.name) == ["Bureau"])
        try await api.removeProvider(made.id, from: "opencode")
        #expect(try await api.providers(of: "opencode").added.isEmpty)
    }

    @Test func whatAnAnswerConsumed() async throws {
        let (launched, api) = try await connect()
        defer { withExtendedLifetime(launched) {} }
        #expect(try await api.usageHistory(days: 7).rows.isEmpty)
        _ = try await api.call(.post, API.sending(to: newID()), body: OutgoingMessage(text: "SAY bonjour"))
        try await until("a count") { try await !api.usageHistory(days: 7).rows.isEmpty }
        let history = try await api.usageHistory(days: 7), day = history.last(7)
        #expect(day.days.last == history.today && day.total == .init(input: 2300, output: 300, cacheRead: 500))
        #expect(day.agents.map(\.id) == ["assistant"])
    }

    @Test func aFactOfTheMemory() async throws {
        let (launched, api) = try await connect()
        _ = try await api.sendIncognito(OutgoingMessage(text: "SAY bonjour"), to: newID())
        let file = launched.server.folder.appending(path: "suba/workspace/MEMORY.md")
        let end = ContinuousClock.now + .seconds(20)
        while !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            try #require(ContinuousClock.now < end)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(try await api.memory().files.allSatisfy { $0.known.isEmpty })
        var memory = try await api.changeFact(in: "MEMORY.md", from: nil, to: " Homelab \n sous Proxmox ")
        #expect(memory.files.first { $0.name == "MEMORY.md" }?.known.map(\.text) == ["Homelab sous Proxmox"])
        memory = try await api.changeFact(in: "MEMORY.md", from: "Homelab sous Proxmox", to: "Homelab")
        #expect(memory.files.first { $0.name == "MEMORY.md" }?.known.map(\.text) == ["Homelab"])
        await #expect { _ = try await api.changeFact(in: "MEMORY.md", from: "Homelab sous Proxmox", to: nil) } throws: { ($0 as? APIError)?.code == .conflict }
        await #expect { _ = try await api.changeFact(in: "MEMORY.md", from: nil, to: String(repeating: "x", count: 5000)) } throws: {
            ($0 as? APIError)?.code == .tooLarge
        }
        memory = try await api.changeFact(in: "MEMORY.md", from: "Homelab", to: nil)
        #expect(memory.files.allSatisfy { $0.known.isEmpty } && memory.agents == [])

        var changes = AgentChanges()
        (changes.name, changes.memory, changes.ownMemory) = ("Coach", false, true)
        let coach = try await api.addAgent(changes)
        #expect(coach.memoryWrite == false && coach.ownMemory == true)
        memory = try await api.changeFact(of: coach.id, in: "OWN_MEMORY.md", from: nil, to: "Développé couché : 80 kg")
        #expect(memory.files(of: coach.id).first?.known.map(\.text) == ["Développé couché : 80 kg"])
        #expect(memory.files.allSatisfy { $0.known.isEmpty })
    }
}
