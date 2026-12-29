import SubaCore
import SubaTesting
import XCTest

final class JourneyTests: TrialCase {
    /// Pair, write, see the answer come, unfold what the agent did, find it in the list.
    func testPairWriteAndRead() throws {
        try launchPaired()
        startConversation()
        let hello = "Bonjour \(Int.random(in: 0..<1_000_000))"
        write("SAY \(hello)")
        waitFor(hello)
        let work = app.buttons["work"]
        XCTAssert(work.waitForExistence(timeout: 10))
        work.tap()
        waitFor("ls projects")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(discussion(hello).waitForExistence(timeout: 5))
    }

    /// What the agent says before an action is among the steps, then in the conversation when the user prefers, at work and afterwards.
    func testWhatIsSaidBetweenTheActions() throws {
        choices = ["-lastMessages", "YES"]  // the conversation is found by its last answer
        func turn(_ isOn: Bool) {
            relaunch(page: "suba://settings/application")
            let toggle = app.switches["Messages intermédiaires"].firstMatch
            XCTAssert(toggle.waitForExistence(timeout: 5))
            if toggle.value as? String != (isOn ? "1" : "0") { toggle.switches.firstMatch.tap() }
            XCTAssertEqual(toggle.value as? String, isOn ? "1" : "0")
            app.tabBars.buttons["Discussions"].tap()
        }
        try launchPaired()
        turn(false)
        startConversation()
        let hello = "Bonjour \(unique)"
        write("SAY \(hello)")
        waitFor(hello)
        XCTAssertFalse(text("Looking.").exists)
        turn(true)
        discussion(hello).tap()
        waitFor("Looking.")
        XCTAssertFalse(text("ls projects").exists)
        try shoot("asides")
        app.buttons["work"].firstMatch.tap()
        waitFor("ls projects")

        let hold = "asides\(unique)"
        write("HOLD \(hold)")
        let said = app.staticTexts.matching(identifier: "Looking.")
        for _ in 0..<40 where said.count < 2 { usleep(250_000) }
        try shoot("asides-at-work")
        XCTAssertEqual(said.count, 2, "once in each answer")
        try server.release(hold)
        waitFor("HELD \(hold)")
        XCTAssertEqual(said.count, 2)
        turn(false)
        discussion("HELD \(hold)").tap()
        XCTAssert(app.buttons["work"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(text("Looking.").exists)
    }

    func testACodeThatWasUsed() async throws {
        let link = try server.link()
        _ = try await API.pair(XCTUnwrap(PairingLink(link)), name: "Autre")
        try launch(link: link)
        let problem = app.descendants(matching: .any)["problem"].firstMatch
        XCTAssert(problem.waitForExistence(timeout: 10))
        XCTAssert(problem.label.contains("expiré"), problem.label)
    }

    /// The server does not answer yet: the address is there to be checked, and the same code is tried again when the app is back.
    func testAServerThatDoesNotAnswer() async throws {
        let proxy = try await Proxy(to: server.port)
        proxy.close()
        try launch(link: server.link(port: proxy.port))
        let problem = app.descendants(matching: .any)["problem"].firstMatch
        XCTAssert(problem.waitForExistence(timeout: 20))
        XCTAssert(problem.label.contains("http://127.0.0.1:\(proxy.port)"), problem.label)
        try shoot("pairing-silent")
        app.buttons["retry"].tap()
        XCTAssert(problem.waitForExistence(timeout: 20))
        XCUIDevice.shared.press(.home)
        XCTAssert(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        try await proxy.open()
        app.activate()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 15), "the app did not try again")
    }

    /// Five messages without a network, the app killed in between: they are there at the next opening, with what was already
    /// read, and leave once, in order.
    func testOffline() async throws {
        let proxy = try await Proxy(to: server.port)
        try launchPaired(port: proxy.port)
        startConversation()
        let word = "pamplemousse\(Int.random(in: 0..<1_000_000))"
        write("SAY \(word)")
        waitFor(word)
        XCTAssert(app.buttons["work"].waitForExistence(timeout: 10))

        proxy.close()
        for number in 1...5 { write("SAY hors ligne \(number)") }
        XCTAssert(app.descendants(matching: .any)["offline"].firstMatch.waitForExistence(timeout: 10))
        relaunch()
        XCTAssert(app.descendants(matching: .any)["offline"].firstMatch.waitForExistence(timeout: 10))
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(word)
        XCTAssert(app.buttons["result"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["result"].firstMatch.tap()
        waitFor("SAY hors ligne 5")

        try await proxy.open()
        // The answers say less: a message that joins a turn at work has none of its own.
        let api = try await otherDevice()
        var received: [String] = []
        for _ in 0..<120 where received.count < 5 {
            try await Task.sleep(for: .milliseconds(500))
            received = try await api.messages(conversation(of: word, api), around: 1).map(\.text).filter { $0.contains("hors ligne") }
        }
        XCTAssertEqual(received.filter { $0.hasPrefix("SAY") }, (1...5).map { "SAY hors ligne \($0)" })
        // The server has them an instant before the app hears it.
        XCTAssert(app.descendants(matching: .any)["offline"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssert(app.descendants(matching: .any)["delivery"].firstMatch.waitForNonExistence(timeout: 5))
    }

    private func conversation(of words: String, _ api: API) async throws -> String {
        let found = try await api.search(words)
        return try XCTUnwrap(found.first).conversation
    }

    func testARemovedDevice() async throws {
        try launchPaired()
        startConversation()
        write("SAY à effacer")
        waitFor("à effacer")
        let other = try await otherDevice(), device = try await otherDevices(other).first
        try await other.removeDevice(XCTUnwrap(device))
        waitFor("Relier cet iPhone à ton serveur")
        XCTAssert(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'ne connaît plus'")).firstMatch.exists)
        relaunch()
        waitFor("Relier cet iPhone à ton serveur")
    }

    /// The iPhone of the test: the last one that was paired before the Mac.
    private func otherDevices(_ api: API) async throws -> [String] {
        try await api.devices().filter { $0.id != api.pairing.device && $0.name != "Le Mac" }.sorted { $0.createdAt > $1.createdAt }.map(\.id)
    }

    func testALockedConversation() async throws {
        FaceID.enroll()
        choices = ["-lastMessages", "YES"]  // what a lock has to hide
        try launchPaired()
        startConversation()
        let secret = "secret \(Int.random(in: 0..<1_000_000))"
        write("SAY \(secret)")
        waitFor(secret)
        let other = try await otherDevice(), conversation = try await conversation(of: secret, other)
        let title = "Coffre \(Int.random(in: 0..<1_000_000))"
        try await other.changeConversations([conversation], ConversationChanges(title: title, locked: true))
        relaunch()
        let row = discussion(title)
        XCTAssert(row.waitForExistence(timeout: 10))
        XCTAssert(row.label.contains("Verrouillée") && !row.label.contains(secret), row.label)
        row.tap()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertFalse(text(secret).exists)
        showFace(toRead: secret)
    }

    /// Locked from another device while it is read here: it hides at once, and asks for Face ID.
    func testLockedWhileOpen() async throws {
        FaceID.enroll()
        try launchPaired()
        startConversation()
        let secret = "secret \(Int.random(in: 0..<1_000_000))"
        write("SAY \(secret)")
        waitFor(secret)
        let other = try await otherDevice()
        try await other.changeConversations([conversation(of: secret, other)], ConversationChanges(title: "Coffre", locked: true))
        XCTAssert(text(secret).waitForNonExistence(timeout: 10))
        showFace(toRead: secret)
    }

    /// An answer that came while it was looked at ends exactly like the same one opened later: no row too short, nothing cut.
    func testWrittenLikeRead() async throws {
        try launchPaired()
        let other = try await otherDevice()
        for number in 0..<3 {
            let conversation = newID()
            relaunch(page: "suba://conversation/\(conversation)")
            XCTAssert(field.waitForExistence(timeout: 10))
            let rows = (0...number).map { "| Dossier \($0) | \(100 + $0) |" }.joined(separator: "\\n")
            let text = "SAY ## Le disque\\n\\nLes copies :\\n\\n| Nom | Avant |\\n|---|---|\\n\(rows)"
            _ = try await other.sendIncognito(OutgoingMessage(text: text), to: conversation)
            waitFor("Dossier \(number)")
            XCTAssert(app.buttons["Copier"].firstMatch.waitForExistence(timeout: 10))
            try await Task.sleep(for: .seconds(2))
            let written = try messages()
            relaunch(page: "suba://conversation/\(conversation)")
            waitFor("Dossier \(number)")
            try await Task.sleep(for: .seconds(1.5))
            let read = try messages()
            if read != written, let folder = ProcessInfo.processInfo.environment["SUBA_SHOTS"] {
                try written.write(to: URL(filePath: folder).appending(path: "written.png"))
                try read.write(to: URL(filePath: folder).appending(path: "read.png"))
            }
            XCTAssertEqual(read, written, "with \(number + 1) rows")
        }
    }

    /// Between the title and the choice of the engine, whose glass is never twice the same, without the edge where the scroll
    /// indicator fades out.
    private func messages() throws -> Data {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let area = CGRect(x: 0, y: image.height / 6, width: image.width * 19 / 20, height: image.height * 2 / 3)
        return try XCTUnwrap(image.cropping(to: area).flatMap { UIImage(cgImage: $0).pngData() })
    }

    func testTheTabs() throws {
        try launchPaired()
        for tab in ["Tâches", "Fichiers", "Réglages"] {
            app.tabBars.buttons[tab].tap()
            XCTAssert(app.staticTexts[tab].firstMatch.waitForExistence(timeout: 5), tab)
        }
        relaunch(page: "suba://settings/server")
        let connection = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Connecté'")).firstMatch
        XCTAssert(connection.waitForExistence(timeout: 10))
    }

    /// Left on the list, the app opens on a new conversation with the default agent. Left in a conversation, it opens there.
    func testWhereItOpens() async throws {
        try launchPaired()
        startConversation()
        let word = "retour \(unique)"
        write("SAY \(word)")
        waitFor(word)
        func reopen() {
            app.terminate()
            app.launchArguments = []
            app.launch()
        }
        reopen()
        waitFor(word)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssert(app.tabBars.buttons["Discussions"].waitForExistence(timeout: 5))
        try shoot("compact")
        reopen()
        XCTAssert(app.navigationBars["Nouvelle discussion"].waitForExistence(timeout: 10))
        XCTAssert(field.exists && !text(word).exists)
    }
}
