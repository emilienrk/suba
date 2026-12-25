import Foundation
import SubaCore

/// A client without a server, on a database in memory: its conversation and its agent are false, and all the rest is what the
/// app really runs.
@MainActor
public final class FalseServer {
    public enum Answer: String, CaseIterable, Sendable {
        /// A few words at a time, like Claude.
        case words
        /// Whole paragraphs, like Codex.
        case paragraphs
        case long
        /// As long, and all at once: most of it waits below the screen.
        case burst
    }

    public nonisolated static let conversation = "trial"

    public let client: Client
    private var revision = 1
    private var position: Int

    /// Of the user and of the agent, in turn.
    public init(messages: [String]) async throws {
        client = try Client(trial: Store())
        position = messages.count
        try await client.store.restart(from: Self.data(["epoch": "trial", "rev": 0, "settings": [String: Int](), "agents": [Self.agent]]))
        let objects = messages.enumerated().map { Self.message("m\($0)", $0 + 1, $1) }
        try await client.store.apply(change: Self.data(["conversations": [Self.object], "messages": objects]), revision: 1)
    }

    public func write(_ answer: Answer) async {
        let isLong = answer == .long || answer == .burst
        let text = isLong ? Samples.answers.map(\.text).joined(separator: "\n") + "\n\nVoilà, c’est tout." : Samples.answer("disque-plein")
        let id = UUID().uuidString
        await change(Self.message("q-\(id)", position + 1, "Fais-moi le tour complet."),
                     Self.message(id, position + 2, "", status: "running", rev: revision + 1))
        position += 2
        for piece in answer == .burst ? [(text, .zero)] : answer == .paragraphs ? Self.paragraphs(text) : Self.words(text) {
            client.live.apply(event: Self.data(["message": id, "step": 1, "add": piece.text]))
            try? await Task.sleep(for: piece.pause)
        }
        await change(Self.message(id, position, text, rev: revision + 1))
        client.live.settle([id])
    }

    /// An agent that says what it does between its actions, and only answers at the end.
    ///
    /// `isActing`: otherwise it only speaks, twice.
    public func work(isActing: Bool = true) async {
        let id = UUID().uuidString, answer = "C’est réparé : la prochaine sauvegarde part cette nuit."
        await change(Self.message("q-\(id)", position + 1, "Répare la sauvegarde."), Self.message(id, position + 2, "", status: "running", rev: revision + 1))
        position += 2
        var step = 0
        func say(_ text: String) async {
            step += 1
            for piece in Self.words(text) {
                client.live.apply(event: Self.data(["message": id, "step": step, "add": piece.text]))
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        func act(_ label: String) async {
            step += 1
            func event(_ ended: [String: any Sendable]) -> Data {
                let action: [String: any Sendable] = ["n": step, "kind": "shell", "label": label, "detail": "", "started_at": 1_766_400_000 + step]
                return Self.data(["message": id, "step": step, "action": action.merging(ended) { $1 }])
            }
            client.live.apply(event: event([:]))
            try? await Task.sleep(for: .milliseconds(150))
            client.live.apply(event: event(["ok": true, "ended_at": 1_766_400_002 + step]))
            try? await Task.sleep(for: .milliseconds(50))
        }
        await say("Je regarde d’abord les **journaux** de cette nuit.")
        guard isActing else {
            await say(answer)
            await change(Self.message(id, position, answer, rev: revision + 1))
            return client.live.settle([id])
        }
        await act("journalctl -u backup")
        await act("df -h")
        await say(Samples.answer("disque-plein"))
        await act("du -sh /srv/*")
        await say("Il reste à relancer le service, avec `systemctl` :\n\n- d’abord un essai à vide ;\n- puis le vrai.")
        await act("systemctl restart backup")
        await say(answer)
        await change(Self.message(id, position, answer, rev: revision + 1, actions: 4))
        client.live.settle([id])
    }

    private func change(_ messages: [String: any Sendable]...) async {
        revision += 1
        _ = try? await client.store.apply(change: Self.data(["messages": messages]), revision: revision)
    }

    private nonisolated static func data(_ object: [String: any Sendable]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    private nonisolated static let agent: [String: any Sendable] = [
        "id": "assistant", "rev": 1, "position": 1, "name": "Assistant", "description": "", "avatar": [String: String](), "backend": "claude",
        "models": [String: String](), "terminal": true, "web": true, "memory": true, "phone": false, "autonomous": false, "secrets": [String](),
    ]

    private nonisolated static let object: [String: any Sendable] = [
        "id": conversation, "rev": 1, "agent": "assistant", "title": "Sauvegarde du homelab", "origin": "app", "pinned": false, "locked": false,
        "archived": false, "created_at": 1_766_400_000, "active_at": 1_766_400_000, "read_through": 1_000_000, "preview": "", "unread": 0,
    ]

    private nonisolated static func message(_ id: String, _ position: Int, _ text: String, status: String = "done", rev: Int = 1, actions: Int = 0) -> [String: any Sendable] {
        let isUser = !position.isMultiple(of: 2)
        return ["id": id, "rev": rev, "conversation": conversation, "position": position, "role": isUser ? "user" : "agent", "kind": "chat",
                "status": status, "text": text, "created_at": 1_766_400_000, "files": [String](), "blocks": [String](), "actions": actions]
    }

    // MARK: Its words

    private typealias Piece = (text: String, pause: Duration)

    private static func words(_ text: String) -> [Piece] {
        var pieces: [Piece] = [], rest = text[...]
        while !rest.isEmpty {
            let piece = rest.prefix(.random(in: 4...60))
            pieces.append((String(piece), .milliseconds(.random(in: 30...180))))
            rest = rest[piece.endIndex...]
        }
        return pieces
    }

    private static func paragraphs(_ text: String) -> [Piece] {
        text.components(separatedBy: "\n\n").map { ($0 + "\n\n", .milliseconds(.random(in: 700...2_200))) }
    }

    /// Always the same conversation, so that two measures can be compared.
    public static func long(_ count: Int = 2_000) -> [String] {
        let questions = [
            "Regarde pourquoi la sauvegarde a raté cette nuit et prépare ce qu’il faut pour la refaire.",
            "C’est quoi demain ?", "Corrige le script.", "Et si on migrait tout sur le nouveau serveur ? Fais-moi un plan.",
            "Compare les vélos longtail", "Relis le compte rendu, j’ai un doute sur le paiement",
            "Pourquoi l’app plante quand je supprime une discussion ?", "Le résumé du matin", "Montre la config du proxy",
            "Explique-moi les index partiels, simplement.", "ok", "Relance",
        ]
        let answers = Samples.answers.map(\.text)
        var seed: UInt64 = 42
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        return (0..<count).map { position in
            let isLast = position >= count - 2
            if position.isMultiple(of: 2) { return questions[isLast ? 0 : random(questions.count)] }
            return isLast ? Samples.answer("disque-plein") : answers[random(answers.count)]
        }
    }

    public static var samples: [String] { Samples.answers.flatMap { [$0.name, $0.text] } }
}
