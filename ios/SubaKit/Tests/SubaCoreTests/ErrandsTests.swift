import Foundation
import Testing
@testable import SubaCore

@MainActor @Suite struct ErrandsTests {
    /// The reminders of the iPhone, and an app that stops at the worst moment: what it was doing is never written down.
    private actor Reminders: Organizing {
        enum Stop { case beforeAdding, afterAdding }
        struct Stopped: Error {}

        private(set) var all: [(title: String, at: Date)] = []
        private var stop: Stop?
        private var problem: PhoneProblem?

        init(_ titles: String...) { all = titles.map { ($0, .now.addingTimeInterval(-3_600)) } }

        func will(stop: Stop? = nil, meet problem: PhoneProblem? = nil) { (self.stop, self.problem) = (stop, problem) }

        func add(_ request: Block.PhoneRequest) async throws -> [String: JSON] {
            if let problem { throw problem }
            if stop == .beforeAdding { throw Stopped() }
            await Task.yield()
            all.append((request.title, .now))
            if stop == .afterAdding { throw Stopped() }
            return ["list": "Rappels"]
        }

        func added(_ request: Block.PhoneRequest, since: Date) -> [String: JSON]? {
            all.contains { $0.title == request.title && $0.at >= since } ? ["list": "Rappels"] : nil
        }

        var titles: [String] { all.map(\.title) }
    }

    private let folder: URL
    private let coffee = Block.PhoneRequest(action: .addReminder, title: "Café", notes: "", list: "", start: "", end: "", place: "")

    init() throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The app, started again.
    private func start(_ reminders: Reminders) -> Errands { Errands(reminders, folder: folder) }

    @Test(arguments: [true, false]) func anAppThatStopsDoesNotAddTwice(hadTime: Bool) async throws {
        let reminders = Reminders("Café")  // an old one, of the same name
        await reminders.will(stop: hadTime ? .afterAdding : .beforeAdding)
        await #expect(throws: Reminders.Stopped.self) { try await start(reminders).add(coffee, for: "b") }
        #expect(await reminders.titles.count == (hadTime ? 2 : 1))
        await reminders.will()
        // The request is still open: the user approves it once more, then again before the server has the answer.
        for _ in 0..<2 { #expect(try await start(reminders).add(coffee, for: "b") == .result(["list": "Rappels"])) }
        #expect(await reminders.titles == ["Café", "Café"])
    }

    @Test func theCardAndTheNotificationAtOnce() async throws {
        let reminders = Reminders(), errands = start(reminders)
        async let card = errands.add(coffee, for: "b")
        async let notification = errands.add(coffee, for: "b")
        #expect(try await card == notification)
        #expect(await reminders.titles == ["Café"])
        _ = try await errands.add(coffee, for: "another request")
        #expect(await reminders.titles.count == 2)
    }

    @Test func nothingIsAddedThatCannotBeWrittenDown() async throws {
        let reminders = Reminders(), errands = start(reminders)
        try FileManager.default.removeItem(at: folder)
        await #expect(throws: (any Error).self) { try await errands.add(coffee, for: "b") }
        #expect(await reminders.titles.isEmpty)
    }

    @Test func whatIOSRefuses() async throws {
        let reminders = Reminders(), errands = start(reminders)
        await reminders.will(meet: .notAllowed)
        #expect(try await errands.add(coffee, for: "b") == .notAllowed)
        await reminders.will(meet: .impossible("no list"))
        #expect(try await errands.add(coffee, for: "c") == .error("no list"))
        #expect(await reminders.titles.isEmpty)
    }
}
