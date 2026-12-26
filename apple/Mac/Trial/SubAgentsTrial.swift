#if DEBUG
import AppKit
import SubaCore
import SubaUI
import SwiftUI

/// An agent that gives missions to sub-agents, against the trial server, in the window of the app.
@MainActor
enum SubAgentsTrial {
    static let scenarios: [String: Trial.Scenario] = ["sub-agents": subAgents]

    private static func release(_ name: String) throws { try Data().write(to: WindowTrial.server.appending(path: "fakes/\(name).released")) }

    private static func words(_ client: Client, _ conversation: String) throws -> [Message] {
        try client.store.messages(client.store.thread(conversation).messages.map(\.id))
    }

    /// Behind the others, the window gets no frame: these are ours.
    private static func checkLine(_ answer: String?) throws {
        guard let list = ChatStage.find(WindowTrial.window?.contentView), let controller = list.nextResponder as? MessageListController else {
            throw Trial.Failure(words: "no list")
        }
        for _ in 0..<200 where !controller.step(1 / 120, since: CACurrentMediaTime()) { break }
        try Trial.check("no line in the window", list.index(of: RowID(message: answer ?? "", part: .agents)) != nil)
    }

    private static func subAgents(_ app: AppModel) async throws {
        let client = try await WindowTrial.fresh(app), router = app.router
        var right = AgentChanges()
        right.delegate = true
        try Trial.check("no right", try await client.api.changeAgent(client.agents[0].id, right).delegate == true)
        let (first, second) = ("mac-\(newID().prefix(6))", "mac-\(newID().prefix(6))")
        func start(_ title: String, _ hold: String, _ more: String = "") -> String {
            #"TOOL delegate {"action": "start", "title": "\#(title)", "text": "HOLD \#(hold)"\#(more)}"#
        }
        let lines = [start("Relecture sécurité", first), start("Tests lents", second, #", "backend": "codex""#), "SAY Deux agents y travaillent."]
        let chief = try await WindowTrial.talk(client, lines.joined(separator: "\n"), "Relire le projet")
        try await Trial.eventually("not two at work") { try client.store.subAgents(of: chief).count { $0.answer?.status == .running } == 2 }
        let agents = try client.store.subAgents(of: chief), launched = try words(client, chief).first { $0.role == .agent }?.id

        // Only their chief is in the sidebar, which says that they work.
        try await WindowTrial.pause(1)
        try Trial.check("they are in the list", try client.store.conversations(.all).map(\.id) == [chief] && client.store.conversations(.all)[0].crew == .atWork)
        router.go(to: .chat(.init(id: chief)))
        try await WindowTrial.pause(1)
        try checkLine(launched)
        try await WindowTrial.inBothThemes("sub-agents-window")

        let model = ChatModel(id: chief, first: .init(agent: client.agents[0].id), client: client, attachments: router.attachments(of: chief, client))
        model.open()
        try await Trial.eventually("the model does not know them") { model.subAgents.count == 2 }
        try Trial.check("no line: \(model.ids.map(\.part))", model.ids.contains(RowID(message: launched ?? "", part: .agents)) && model.row(launched ?? "")?.agentCount == 2)
        try Trial.check("nothing stops them", model.commands(startingWith: "stop").map(\.name) == ["stop"])
        for isDark in [true, false] {
            await Trial.shoot(SubAgentBars(model: model).padding(20).background(Palette.background).environment(client), "sub-agents-bars-\(isDark ? "dark" : "light")",
                              CGSize(width: 640, height: 130), isDark: isDark)
        }

        for isDark in [true, false] {
            let stage = try ChatStage(client, .init(id: chief), isDark: isDark), line = RowID(message: launched ?? "", part: .agents)
            try await stage.wait("no line in the list") { stage.list.index(of: line) != nil }
            stage.settle()
            let index = stage.list.index(of: line) ?? 0
            try Trial.check("the line has no height", stage.list.rect(at: index).height > 20)
            try stage.checkRows("their chief")
            stage.shoot("sub-agents-line-\(isDark ? "dark" : "light")")
            stage.close()
        }

        // Over its chief, where going back leads. The sidebar still shows the chief.
        router.open(subAgent: agents[0].id)
        try await WindowTrial.pause(1)
        try Trial.check("not over its chief: \(router.discussions)", router.discussions.map(\.id) == [chief, agents[0].id])
        if case .chat(let place)? = router.place { try Trial.check("another line", place.id == chief) }
        try await WindowTrial.inBothThemes("sub-agent-window")
        router.go(to: .chat(.init(id: chief)))
        router.open(conversation: agents[1].id)
        try Trial.check("found on its own: \(router.discussions)", router.discussions.map(\.id) == [chief, agents[1].id])
        router.leave(chief)
        try Trial.check("it stays over nothing: \(router.discussions)", router.discussions.isEmpty)

        // What it says between its actions shows, whatever the user chose, and what its chief wrote is no bubble.
        UserDefaults.standard.set(false, forKey: Preferences.asides)
        defer { UserDefaults.standard.removeObject(forKey: Preferences.asides) }
        let own = ChatModel(id: agents[0].id, first: .init(agent: client.agents[0].id), client: client, attachments: router.attachments(of: agents[0].id, client))
        own.open()
        try await Trial.eventually("its asides: \(own.rows.map(\.hasAsides))") { own.rows.contains(where: \.hasAsides) }
        try Trial.check("a bubble", own.isSubAgent && own.ids.contains { $0.part == .mission } && !own.ids.contains { $0.part == .bubble })

        try release(first)
        try await Trial.eventually("one is not over") { model.subAgents.count(where: \.isAtWork) == 1 }
        try Trial.check("woken too early", try words(client, chief).count { $0.role == .agent } == 1)
        try release(second)
        try await Trial.eventually("not woken") { try words(client, chief).count { $0.role == .agent && $0.status == .done } == 2 }
        try await Trial.eventually("the reports show: \(model.ids.map(\.part))") { model.rows.count { $0.message.isReport } == 2 && model.rows.filter { $0.message.isReport }.allSatisfy(\.ids.isEmpty) }
        router.go(to: .chat(.init(id: chief)))
        try await WindowTrial.pause(1)
        try checkLine(launched)
        try await WindowTrial.inBothThemes("sub-agents-over")

        // The user goes on with one of them, and nobody is woken.
        own.draft.text = ""
        _ = own.send("SAY parce que")
        try await Trial.eventually("no answer") { try words(client, agents[0].id).last?.text == "parce que" }
        try await WindowTrial.pause(1)
        try Trial.check("woken by the user's words", try words(client, chief).count { $0.role == .agent } == 2)
        model.close()
        own.close()
        try await client.delete([chief])
        try await Trial.eventually("they outlive it") { try client.store.conversation(agents[0].id) == nil && client.store.conversation(agents[1].id) == nil }
    }
}
#endif
