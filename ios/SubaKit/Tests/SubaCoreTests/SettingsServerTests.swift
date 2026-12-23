import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// What the settings ask of the real server.
@MainActor @Suite struct SettingsServerTests {
    private static let repository = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

    private func launch() async throws -> (LaunchedServer, API) {
        let launched = try await LaunchedServer(repository: Self.repository.appending(path: "server"))
        let link = try #require(PairingLink(launched.server.link()))
        return (launched, API(try await API.pair(link, name: "Test"), shelf: .none))
    }

    private func until(_ what: Comment, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while !condition() {
            try #require(ContinuousClock.now < end, what)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    @Test func aLogin() async throws {
        let (launched, api) = try await launch(), attempt = LoginAttempt("claude", api: api)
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

    @Test func aFactOfTheMemory() async throws {
        let (launched, api) = try await launch()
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
        #expect(memory.files.allSatisfy { $0.known.isEmpty })
    }
}
