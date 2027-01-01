import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// The choices of models, that a real server keeps for all the devices.
@MainActor @Suite struct ModelsServerTests {
    private func device(_ launched: LaunchedServer, _ name: String, _ defaults: UserDefaults, folder: URL? = nil) async throws -> Client {
        let client = try Client(api: API(await pair(launched.server, name: name), shelf: .none), store: Store(), folder: folder, shared: nil,
                                background: .default, defaults: defaults)
        client.resume()
        try await until("\(name) is connected") { client.isConnected && client.settings != nil }
        return client
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "suba-tests-\(UUID().uuidString)")! }

    @Test func theyFollowTheUser() async throws {
        let launched = try await launch(), old = defaults(), key = Client.modelChoicesKey
        old.set(#"{"claude": {"pinned": ["claude-opus-5"], "hidden": ["opus"]}}"#, forKey: key)
        let phone = try await device(launched, "phone", old), mac = try await device(launched, "mac", defaults())
        await phone.loadBackends()
        let claude = try #require(phone.backends.first { $0.name == "claude" })
        #expect(phone.modelChoices.pinned(of: claude).map(\.id) == ["claude-opus-5"], "nothing goes away meanwhile")
        try await until("the first device gives its own") { mac.modelChoices.hidden(of: claude).map(\.id) == ["opus"] }
        try await until("they do not stay on the device") { old.string(forKey: key) == nil }

        // Several touches in a row: each one shows at once, and the last one wins.
        var problems: [any Error] = []
        for effort in ["low", "high", "max"] {
            var next = mac.modelChoices
            next.setEffort(effort, for: "opus", of: claude)
            next.pin("opus", of: claude)
            mac.change(next) { problems.append($0) }
            #expect(mac.modelChoices == next)
        }
        try await until("the other device") { phone.modelChoices.effort("opus", of: claude) == "max" }
        try await until("it is kept") { mac.wantedChoices == nil }
        #expect(mac.modelChoices == phone.modelChoices && phone.modelChoices.pinned(of: claude).count == 2 && problems.isEmpty)

        let kept = mac.modelChoices
        var wrong = kept
        wrong.setEffort("huge", of: claude)
        mac.change(wrong) { problems.append($0) }
        #expect(mac.modelChoices == wrong)
        try await until("a refusal is said") { (problems.first as? APIError)?.code == .invalid }
        #expect(mac.modelChoices == kept)

        // What a device had does not replace what the server has.
        let late = defaults()
        late.set(#"{"claude": {"pinned": [], "hidden": ["claude-opus-5"]}}"#, forKey: key)
        let tablet = try await device(launched, "tablet", late)
        try await until("its own are dropped") { late.string(forKey: key) == nil }
        #expect(tablet.modelChoices == kept)
        for client in [phone, mac, tablet] { await client.close() }
    }

    /// The copy of the settings dates from a server that did not know of them.
    @Test func aServerThatWasUpdated() async throws {
        let launched = try await launch(), client = try await device(launched, "phone", defaults())
        try await client.store.keep(settings: ServerSettings(archiveAfterDays: 30))
        try await until("an older server") { client.settings?.modelChoices == nil }
        let claude = try Wire.decode(Backend.self, from: Data(#"{"name": "claude", "label": "", "installed": true, "version": "", "problem": "", "models": [{"id": "opus", "label": "Opus"}], "efforts": [], "withholds": [], "accounts": []}"#.utf8))
        var choices = ModelChoices()
        choices.pin("opus", of: claude)
        client.change(choices) { _ in }
        #expect(!client.keepsEfforts && client.modelChoices == choices && client.wantedChoices == nil)
        #expect(Client.localChoices(client.defaults) == choices, "it stays on the device")
        await client.shareModelChoices()
        #expect(client.keepsEfforts && client.modelChoices == choices && client.localChoices.isEmpty)
        #expect(try await client.api.settings().modelChoices == choices)
        await client.close()
    }

    @Test func theNamesAreThereFromTheStart() async throws {
        let folder = URL.temporaryDirectory.appending(path: "suba-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = try await launch(), first = try await device(launched, "phone", defaults(), folder: folder)
        #expect(first.backends.isEmpty && first.model("opus", of: "claude").label == "Opus")
        await first.loadBackends()
        #expect(first.model("opus", of: "claude").label == "Opus 5.5" && first.model("test/one", of: "opencode").label == "One")
        #expect(Client.keptBackends(folder) == first.backends)
        await first.close()
    }
}
