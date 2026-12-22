import SubaCore
import SubaSamples
import SwiftUI

/// A false conversation and its false agent, to try the message list without a server. Replaced by the real ones in A2.
@MainActor
final class TrialConversation {
    enum Change {
        /// The user wrote: the list goes to the bottom, wherever it was.
        case sent
        case rows
        case older
        case text
    }

    enum Trial: String, CaseIterable {
        case words, paragraphs, long, unasked

        var title: LocalizedStringKey {
            switch self {
            case .words: "Réponse au fil de l’eau (Claude)"
            case .paragraphs: "Réponse par gros blocs (Codex)"
            case .long: "Réponse très longue"
            case .unasked: "Message reçu dans 4 secondes"
            }
        }
    }

    let title: String
    /// Newest first, as the table wants them.
    private(set) var rows: [MessageRow] = []
    private(set) var writing: MessageRow?
    var onChange: ((Change) -> Void)?

    private let history: [Message]
    private var byId: [String: MessageRow] = [:]
    private var loaded = 0
    private var isLoading = false
    private var next = 0
    private var agent: Task<Void, Never>?

    init(title: String, history: [Message]) {
        self.title = title
        self.history = history
        let page = Array(history.suffix(60))
        add(page, Self.blocks(page))
    }

    func row(_ id: String) -> MessageRow? { byId[id] }

    /// Does nothing when the beginning of the conversation is already there.
    func loadOlder() {
        guard !isLoading, loaded < history.count else { return }
        isLoading = true
        let page = Array(history.dropLast(loaded).suffix(40))
        Task {
            let parsed = await Self.parse(page)
            add(page, parsed)
            isLoading = false
            onChange?(.older)
        }
    }

    private func add(_ page: [Message], _ blocks: [[MarkdownBlock]]) {
        let older = zip(page, blocks).reversed().map { MessageRow($0, blocks: $1) }
        for row in older { byId[row.message.id] = row }
        rows += older
        loaded += older.count
    }

    @concurrent private static func parse(_ page: [Message]) async -> [[MarkdownBlock]] { blocks(page) }

    private nonisolated static func blocks(_ page: [Message]) -> [[MarkdownBlock]] {
        page.map { $0.role == .agent ? MarkdownParser.blocks($0.text) : [] }
    }

    // MARK: The false agent

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A pasted answer comes back as it is: that is how to try one's own.
        let isPasted = text.contains("\n") || text.count > 200
        ask(text, answer: isPasted ? text : nextAnswer(), byParagraphs: false)
    }

    func start(_ trial: Trial) {
        switch trial {
        case .words: ask("Raconte-moi, au fil de l’eau.", answer: nextAnswer(), byParagraphs: false)
        case .paragraphs: ask("Même chose, par gros blocs.", answer: nextAnswer(), byParagraphs: true)
        case .long:
            ask("Fais-moi le tour complet.", answer: Samples.answers.map(\.text).joined(separator: "\n"), byParagraphs: false)
        case .unasked:
            Task {
                try? await Task.sleep(for: .seconds(4))
                answer(nextAnswer(), byParagraphs: false, change: .rows)
            }
        }
    }

    private func nextAnswer() -> String {
        defer { next += 1 }
        let order = ["disque-plein", "erreur", "script", "comparatif", "plan", "citation", "swift", "explication", "seance"]
        return Samples.answer(order[next % order.count])
    }

    private func ask(_ text: String, answer: String, byParagraphs: Bool) {
        insert(MessageRow(Message(id: UUID().uuidString, position: 0, role: .user, text: text)))
        if let writing {  // the message joins the work: the answer moves after it
            rows.removeAll { $0 === writing }
            rows.insert(writing, at: 0)
            onChange?(.sent)
        } else {
            self.answer(answer, byParagraphs: byParagraphs, change: .sent)
        }
    }

    private func answer(_ text: String, byParagraphs: Bool, change: Change) {
        guard writing == nil else { return }
        let shown = AnswerText()
        let row = MessageRow(Message(id: UUID().uuidString, position: 0, role: .agent, status: .running, text: text), writing: shown)
        insert(row)
        writing = row
        onChange?(change)
        agent = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            for piece in byParagraphs ? Self.paragraphs(text) : Self.words(text) {
                shown.receive(piece.text)
                self?.onChange?(.text)
                try? await Task.sleep(for: piece.pause)
            }
            shown.finish()
            self?.onChange?(.text)
        }
    }

    /// Everything that the agent wrote is on screen.
    func answerShown() {
        writing = nil
    }

    private func insert(_ row: MessageRow) {
        byId[row.message.id] = row
        rows.insert(row, at: 0)
    }

    private typealias Piece = (text: String, pause: Duration)

    /// Claude sends a few words at a time, irregularly.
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

    // MARK: The false history

    static func long(_ count: Int = 2_000) -> [Message] {
        let questions = [
            "Regarde pourquoi la sauvegarde a raté cette nuit et prépare ce qu’il faut pour la refaire.",
            "C’est quoi demain ?", "Corrige le script.", "Et si on migrait tout sur le nouveau serveur ? Fais-moi un plan.",
            "Compare les vélos longtail", "Relis le compte rendu, j’ai un doute sur le paiement",
            "Pourquoi l’app plante quand je supprime une discussion ?", "Le résumé du matin", "Montre la config du proxy",
            "Explique-moi les index partiels, simplement.", "ok", "Relance",
        ]
        let answers = Samples.answers.map(\.text)
        // Always the same conversation, so that two measures can be compared.
        var seed: UInt64 = 42
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        return (0..<count).map { position in
            let isLast = position >= count - 2
            let text = position.isMultiple(of: 2)
                ? questions[isLast ? 0 : random(questions.count)]
                : isLast ? Samples.answer("disque-plein") : answers[random(answers.count)]
            return Message(id: "m\(position)", position: position, role: position.isMultiple(of: 2) ? .user : .agent, text: text)
        }
    }

    static var samples: [Message] {
        Samples.answers.enumerated().flatMap { index, answer in
            [
                Message(id: "q\(index)", position: 2 * index, role: .user, text: answer.name),
                Message(id: "a\(index)", position: 2 * index + 1, role: .agent, text: answer.text),
            ]
        }
    }
}
