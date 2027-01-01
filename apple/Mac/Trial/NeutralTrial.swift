#if DEBUG
import AppKit
import SubaCore
import SwiftUI

/// An agent that only gets its prompt: made on its page, then chosen for a conversation.
@MainActor
enum NeutralTrial {
    static let scenarios: [String: Trial.Scenario] = ["neutral": run]

    private static func run(_ app: AppModel) async throws {
        let client = try await WindowTrial.fresh(app)
        app.router.open(.newAgent)
        func settings() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true && $0.isVisible } }
        try await Trial.eventually("no settings") { settings() != nil }
        let screen = Screen(settings()!)
        try await Trial.eventually("no page") { screen.has("Nouvel agent") }
        try await screen.type("Rimes", in: "Nom")
        try await screen.press("neutral")
        try await Trial.eventually("not neutral") { screen.has("Premier message") && !screen.has("Sa propre mémoire") && !screen.has("Serveurs MCP") }
        try await screen.shoot("neutral-empty")
        try Trial.check("made without a prompt", (try await screen.find("Créer").object as? NSControl)?.isEnabled != true)
        let prompt = (1...700).map { "Règle \($0) : réponds en vers." }.joined(separator: "\n") + "\nSAY Bonjour à toi, que veux-tu de moi ?"
        try await screen.type(prompt, in: "instructions")
        try await screen.press("suba-tools")
        try await screen.shoot("neutral-typed")
        try await screen.press("Créer")
        try await Trial.eventually("not made") { client.neutralAgents.count == 1 }
        let agent = client.neutralAgents[0], made = try await client.api.agent(agent.id)
        try Trial.check("made otherwise: \(made)", made.instructions?.count ?? 0 > 15_000 && made.subaTools == true && made.terminal && made.web)
        try await Trial.eventually("it can still change") { screen.has("Agent neutre") && !screen.has("Ce choix est définitif.") }
        try Trial.check("not last", client.agents.last?.id == agent.id)
        try await screen.shoot("neutral-made")

        app.router.startConversation(with: agent.id, client)
        let id = app.router.discussions[0].id
        try await Trial.eventually("no answer") { try client.store.thread(id).conversation?.preview.contains("Bonjour à toi") == true }
        try await WindowTrial.pause(1)
        WindowTrial.shoot("neutral-conversation", WindowTrial.window)
        let messages = try client.store.messages(client.store.thread(id).messages.map(\.id))
        try Trial.check("the prompt came: \(messages)", messages.map(\.isHidden) == [true, false] && messages[0].text.isEmpty)
        let model = ChatModel(id: id, first: .init(agent: agent.id), client: client, attachments: app.router.attachments(of: id, client))
        try Trial.check("the prompt shows", model.rows.allSatisfy { !$0.message.isHidden || $0.ids.isEmpty })
        try Trial.check("another title", model.conversation?.name == "Rimes")

        // Private, it begins too, and so does the one after `/new`.
        app.router.startConversation(with: agent.id, isIncognito: true, client)
        let secret = app.router.discussions[0].id
        try await Trial.eventually("no private answer") { client.live.rooms[secret]?.messages.last?.text.contains("Bonjour à toi") == true }
        try await WindowTrial.pause(1)
        WindowTrial.shoot("neutral-private", WindowTrial.window)
        let next = Router.Chat.starting(with: agent.id, isIncognito: true, client)
        try Trial.check("not private any more: \(next)", next.isIncognito && next.begins != nil && (try client.store.thread(next.id).pending.isEmpty))

        // Nobody chose it: nothing begins.
        app.router.newConversation(with: agent.id)
        try await WindowTrial.pause(1)
        try Trial.check("it began by itself", try client.store.conversations(.all).count == 1)
        try await client.api.deleteAgent(agent.id)
    }
}
#endif
