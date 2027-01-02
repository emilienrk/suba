import Foundation
import SubaTesting
import Synchronization
import Testing
@testable import SubaCore

/// What the widgets « Quotas » show, without a server.
@Suite struct QuotaGlanceTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ label: String, _ used: Double, resets hours: Double? = nil) -> Usage.Window {
        .init(label: label, used: used, resetsAt: hours.map { Self.now + $0 * 3_600 })
    }

    private func subscription(_ name: String, _ windows: Usage.Window..., said hours: Double = 0) -> Usage.Subscription {
        .init(name: name, label: name.capitalizedFirst, at: Self.now - hours * 3_600, windows: windows)
    }

    private func known(_ subscriptions: Usage.Subscription..., read hours: Double = 0) -> SharedFolder.Quotas {
        .init(device: "iphone", readAt: Self.now - hours * 3_600, subscriptions: subscriptions)
    }

    @Test(arguments: [
        ([nil], "codex", ["codex"]),
        ([nil], "opencode", ["claude"]),  // it has no limit
        ([nil], nil, ["claude"]),
        (["opencode"], "codex", ["opencode"]),
        (["gone"], "codex", ["codex"]),
        ([nil, nil], "codex", ["codex", "claude"]),
        ([nil, "codex"], "codex", ["claude", "codex"]),
        (["agy", "agy"], "codex", ["agy", "codex"]),
    ] as [([String?], String?, [String])])
    func whichSubscriptions(wishes: [String?], preferred: String?, names: [String]) {
        let quotas = known(subscription("opencode"), subscription("claude", window("5 h", 10)), subscription("codex", window("5 h", 90)), subscription("agy", window("week", 50)))
        #expect(quotas.shown(wishes, preferred: preferred).map(\.name) == names)
    }

    @Test func fewerSubscriptionsThanAskedFor() {
        #expect(known(subscription("claude")).shown([nil, nil], preferred: nil).map(\.name) == ["claude"])
        #expect(known().shown([nil, "claude"], preferred: "claude").isEmpty)
    }

    @Test func theLimitThatStopsTheWorkFirst() {
        let claude = subscription("claude", window("5 h", 91, resets: 2), window("week", 60, resets: 50), window("seven_day_opus", 60))
        #expect(claude.byUrgency(at: Self.now).map(\.label) == ["5 h", "week", "seven_day_opus"])
        #expect(claude.byUrgency(at: Self.now + 2 * 3_600).map(\.label) == ["week", "seven_day_opus", "5 h"])
        #expect(claude.byUrgency(at: Self.now + 90 * 3_600).map(\.label) == ["seven_day_opus", "5 h", "week"])
        #expect(subscription("opencode").byUrgency(at: Self.now).isEmpty)
    }

    @Test func whatIsLeft() {
        let five = window("5 h", 85.6, resets: 2), later = Self.now + 2 * 3_600
        #expect(five.left(at: Self.now) == 14 && five.isLow(at: Self.now) && five.used(at: Self.now) == 85.6)
        #expect(five.left(at: later) == 100 && !five.isLow(at: later) && five.used(at: later) == 0)
        #expect(window("week", 100).left(at: Self.now) == 0 && window("week", 130).left(at: Self.now) == 0)
    }

    /// Without the network, each limit starts again on time, and an old statement says so.
    @Test func whatChangesByItself() throws {
        let claude = subscription("claude", window("5 h", 40, resets: 2), window("week", 30, resets: 50), said: 1)
        let codex = subscription("codex", window("5 h", 10, resets: 2), window("week", 5, resets: -1), said: 4)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let glance = QuotaGlance.known(known(claude, codex, subscription("agy", window("week", 1, resets: 7))))
        let moments = glance.moments([nil, nil], preferred: nil, from: Self.now, calendar: calendar)
        #expect(moments.map { $0.date.timeIntervalSince(Self.now) / 3_600 } == [0, 2, 16, 50])  // now is 8 h
        #expect(moments.allSatisfy { $0.problem == nil && $0.subscriptions == [claude, codex] })
        #expect(moments.map { $0.statement(of: claude) != nil } == [false, true, true, true])
        #expect(moments.map { $0.statement(of: codex) } == Array(repeating: codex.at, count: 4))
    }

    @Test func whenTheServerDoesNotAnswer() {
        let claude = subscription("claude", window("5 h", 40)), glance = QuotaGlance.known(known(claude, read: 1))
        #expect(glance.moments([nil], preferred: nil, from: Self.now).first?.statement(of: claude) == claude.at)
        #expect(glance.nextReading(after: Self.now) < QuotaGlance.known(known(claude)).nextReading(after: Self.now))
    }

    @Test func whenThereIsNothingToShow() {
        func problems(_ glance: QuotaGlance) -> [QuotaGlance.Moment.Problem?] { glance.moments([nil], preferred: nil).prefix(1).map(\.problem) }
        #expect(problems(.unpaired) == [.unpaired] && problems(.unknown) == [.silent] && problems(.known(known())) == [.noEngine])
        #expect(problems(.known(known(subscription("claude")))) == [nil])
        #expect(subscription("claude").silence != Usage.Subscription(name: "claude", label: "Claude", windows: []).silence)
    }
}

/// How the widgets read the quotas of the real server, next to the app.
@MainActor @Suite struct QuotaServerTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    private func shared() throws -> SharedFolder {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return SharedFolder(folder)
    }

    private func subscriptions(_ glance: QuotaGlance) -> [Usage.Subscription] { if case .known(let quotas) = glance { quotas.subscriptions } else { [] } }

    /// Another hour has passed.
    private func age(_ shared: SharedFolder, of device: String) throws {
        var quotas = try #require(shared.quotas(of: device))
        quotas.readAt = .now - 3_600
        try shared.write(quotas)
    }

    @Test func withoutTheApp() async throws {
        let launched = try await launch(), proxy = try await Proxy(to: launched.server.port), shared = try shared()
        defer { try? FileManager.default.removeItem(at: folder) }
        let credentials = try await pair(launched.server, port: proxy.port), device = credentials.pairing.device
        #expect(await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { nil }) == .unpaired)

        let first = await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { credentials })
        // It waited for the CLIs.
        #expect(subscriptions(first).first { $0.name == "codex" }?.windows.map(\.used) == [68, 0])
        proxy.close()
        #expect(await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { credentials }) == first, "it was just read, by another widget or by the app")

        try age(shared, of: device)
        let offline = await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { credentials })
        #expect(subscriptions(offline) == subscriptions(first) && !offline.isRecent(at: .now))

        // Paired again, as another device: what the first one knew is not shown.
        let pairing = Pairing(url: credentials.pairing.url, headers: [:], device: "another"), another = Credentials(pairing: pairing, key: credentials.key)
        #expect(await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { another }) == .unknown)
    }

    @Test func unpairedMeanwhile() async throws {
        let launched = try await launch(), shared = try shared(), credentials = try await pair(launched.server), isPaired = Mutex(true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let glance = await QuotaGlance.read(shared, shelf: Access.Shelf.none) {
            isPaired.withLock { paired in defer { paired = false }; return paired ? credentials : nil }
        }
        #expect(glance == .unpaired && shared.quotas(of: credentials.pairing.device) == nil)
    }

    @Test func removedFromAnotherDevice() async throws {
        let launched = try await launch(), shared = try shared(), credentials = try await pair(launched.server), device = credentials.pairing.device
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { credentials })
        try age(shared, of: device)
        try await API(pair(launched.server), shelf: .none).removeDevice(device)
        #expect(await QuotaGlance.read(shared, shelf: Access.Shelf.none, credentials: { credentials }) == .unpaired)
        #expect(shared.quotas(of: device) == nil)
    }

    @Test func fromTheApp() async throws {
        let launched = try await launch(), shared = try shared(), credentials = try await pair(launched.server), device = credentials.pairing.device
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try Client(api: API(credentials, shelf: .none), store: Store(), folder: folder.appending(path: "app"), shared: shared,
                                background: .default)
        var told = 0
        client.onQuotas = { told += 1 }
        client.resume()
        try await until("the CLI of the default agent") { told == 1 }
        #expect(shared.snapshot()?.agents.first?.backend == "claude" && shared.quotas(of: device) == nil)
        try await until("the CLIs have answered") { try await !client.usage().refreshing }
        #expect(told == 2 && shared.quotas(of: device)?.subscriptions.count == 4)
        _ = try await client.usage()
        #expect(told == 2, "nothing is new")
        await client.erase()
        #expect(shared.quotas(of: device) == nil)
    }
}
