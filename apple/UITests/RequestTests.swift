import AppIntents
import AppIntentsTesting
import SubaCore
import SubaTesting
import XCTest

/// « Demander à un agent », « Dernière réponse » and « Lancer une tâche », as iOS runs them for a shortcut, and what the iPhone shows meanwhile.
final class RequestTests: NoticeCase {
    private let word = "mandarine\(Int.random(in: 0..<1_000_000))"
    /// How long an agent works, in seconds. iOS leaves thirty of them to an action that does not ask for more.
    private let hold = ProcessInfo.processInfo.environment["SUBA_HOLD"].flatMap(Double.init) ?? 45

    private var actions: IntentDefinitions {
        IntentDefinitions(bundleIdentifier: String(Bundle(for: Self.self).bundleIdentifier!.dropLast(".uitests".count)))
    }

    private var ask: AppIntentDefinition { actions.intents["AskIntent"] }

    /// Not on the main actor, which a test holds while it looks for something on the screen.
    private func start(_ intent: AnyAppIntent) -> Task<String?, any Error> {
        Task.detached { try await intent.run().value as String? }
    }

    /// The action ends with these words, for the user.
    private func fail(_ intent: AnyAppIntent, _ words: String, line: UInt = #line) async {
        do {
            let answer = try await start(intent).value
            XCTFail("an answer: \(answer ?? "nothing")", line: line)
        } catch {
            XCTAssert(error.localizedDescription.contains(words), "\(error.localizedDescription)", line: line)
        }
    }

    /// The one that the action made, as another device sees it.
    private func conversation(with word: String) async throws -> String {
        for _ in 0..<150 {
            if let found = try await other.search(word).first { return found.conversation }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Missing(description: "the conversation about \(word)")
    }

    /// Apple was asked to show nothing with these words, once the server has had the time to see that the iPhone is gone.
    private func isSilent(about words: String...) async throws {
        try await Task.sleep(for: .seconds(4))
        let sent = try String(contentsOf: server.folder.appending(path: "apple.jsonl"), encoding: .utf8).split(separator: "\n")
        let heard = sent.filter { line in line.contains(#""type": "alert""#) && words.allSatisfy { line.contains($0) } }
        XCTAssertEqual(heard, [], "it rang although the shortcut has the answer")
    }

    func testWithTheAppClosed() async throws {
        leave(closed: true)
        let answer = try await start(ask.makeIntent(text: "SAY **\(word)**", waits: true)).value
        XCTAssertEqual(answer, word)
        XCTAssertFalse(isOpen)
        try await isSilent(about: conversation(with: word))
    }

    func testALongWork() async throws {
        leave()
        let begun = ContinuousClock.now, asking = start(ask.makeIntent(text: "HOLD \(word)\nSAY \(word)", waits: true))
        try await Task.sleep(until: begun + .seconds(hold))
        try server.release(word)
        let answer = try await asking.value
        XCTAssertEqual(answer, word)
        XCTAssertFalse(isOpen)
        try await isSilent(about: conversation(with: word))
    }

    func testTheAppDies() async throws {
        leave()
        let asking = start(ask.makeIntent(text: "HOLD \(word)\nSAY \(word)", waits: true))
        let conversation = try await conversation(with: word)
        try await message(conversation) { $0.status == .running }
        app.terminate()
        if case .success(let answer) = await asking.result { XCTFail("an answer: \(answer ?? "nothing")") }
        try server.release(word)
        try need(banner(word), "the notification", 15)
        let sent = try await messages(conversation).filter { $0.role == .user }
        XCTAssertEqual(sent.count, 1)
    }

    func testAQuestion() async throws {
        leave()
        let question = #"TOOL ask_user {"question": "La \#(word) est mûre. Je la cueille ?", "options": ["Oui", "Non"]}"#
        await fail(ask.makeIntent(text: question, waits: true), "L’agent attend ta réponse")
        try need(banner(word), "the question", 15)
    }

    func testWhatIsGiven() async throws {
        leave()
        let file = IntentFile(data: Data("42".utf8), filename: "relevé.txt", type: .plainText)
        let answer = try await start(ask.makeIntent(text: "SAY \(word)", content: "https://example.com", files: [file], waits: false)).value
        XCTAssertNil(answer)
        let conversation = try await conversation(with: word)
        let sent = try await message(conversation) { $0.role == .user }
        XCTAssertEqual([sent.shared, sent.files.first?.name], ["https://example.com", "relevé.txt"])
        try need(banner(word), "the notification, as nobody waits", 20)
    }

    func testATask() async throws {
        let create = #"TOOL task {"action": "create", "name": "\#(word)", "schedule": "0 8 * * 1-5", "prompt": "SAY # Trois \#(word)s"}"#
        let conversation = newID(), tasks = actions.entities["TaskEntity"]
        leave(closed: true)
        _ = try await other.sendIncognito(OutgoingMessage(text: create), to: conversation)
        let told = try await message(conversation) { $0.role == .agent && $0.status == .done }.text
        let task = tasks.makeReference(identifier: String(try XCTUnwrap(told.firstMatch(of: /Task (\w+) created/)).1))
        let offered = try await tasks.suggestedEntities().map(\.identifier)
        XCTAssert(offered.contains(task.identifier), "\(offered)")
        let last = actions.intents["LastAnswerIntent"].makeIntent(source: task)
        await fail(last, "aucune réponse")
        let answer = try await start(actions.intents["RunTaskIntent"].makeIntent(task: task, waits: true)).value
        XCTAssertEqual(answer, "Trois \(word)s")
        let again = try await start(last).value
        XCTAssertEqual(again, answer)
        XCTAssertFalse(isOpen)
        try await isSilent(about: #""type": "task""#, word)
    }

    /// Chosen in a shortcut, then locked or deleted. Nothing goes to another conversation, nor to the default agent, in its place.
    func testWhatCannotBeChosenAnyMore() async throws {
        let conversation = try await say("SAY \(word)", in: word), entities = actions.entities["ConversationEntity"]
        leave()
        var offered = try await entities.suggestedEntities().count, found = try await entities.entities(matching: word).count
        XCTAssertEqual(found, 1)
        try await other.changeConversations([conversation], ConversationChanges(locked: true))
        offered -= try await entities.suggestedEntities().count
        found = try await entities.entities(matching: word).count
        XCTAssertEqual([offered, found], [1, 0])
        await fail(ask.makeIntent(text: "SAY secret", conversation: entities.makeReference(identifier: conversation), waits: true), "verrouillée")
        await fail(ask.makeIntent(text: "SAY secret", conversation: entities.makeReference(identifier: "nowhere"), waits: true), "n’est plus sur le serveur")
        await fail(ask.makeIntent(text: "SAY secret", agent: actions.entities["AgentEntity"].makeReference(identifier: "nobody"), waits: true), "n’est plus sur le serveur")
        let sent = try await other.search("secret")
        XCTAssert(sent.isEmpty)
    }
}
