import Observation
import SubaCore
import SubaUI
import SwiftUI

/// A row of the list: a part of a message. A long answer has a row for each of its blocks.
struct RowID: Hashable {
    enum Part: Hashable {
        // Of the user
        case shared, bubble, refusal
        /// The button that ends its wait.
        case join
        /// What the chief wrote to its sub-agent.
        case mission
        /// A line in small letters, for what is not a message.
        case event
        // Of an agent
        case work
        /// A block of Markdown.
        case text(Int)
        case outcome, actions
        /// The sub-agents that it started.
        case agents
        // Of both
        /// Above it, when its agent knew nothing of what comes before.
        case wave
        /// The pictures, with those of the messages sent right after it.
        case album
        case file(String)
        /// A part that the user can act on.
        case block(String)
    }

    let message: String
    let part: Part

    var isText: Bool {
        if case .text = part { true } else { false }
    }

    /// The user can unfold it.
    var folds: Bool {
        switch part {
        case .work, .block: true
        default: false
        }
    }
}

/// A message on screen, with its Markdown. Its views observe it: they change without the list.
@MainActor @Observable
final class MessageRow: Identifiable {
    enum Delivery: Equatable {
        case received
        /// In the outbox.
        case leaving
        /// The server refused it, with this code.
        case refused(String)
    }

    let id: String
    private(set) var message: Message
    private(set) var delivery: Delivery
    /// Only for an agent.
    private(set) var answer: AnswerText?
    /// The answers to its blocks that the server does not have: on their way, or refused.
    private(set) var pendingAnswers: [String: MessageThread.Answer]
    /// The pictures that it shows. None when those of a message before it take its own.
    private(set) var album: [File] = []
    /// What the agent did. Null until it is asked for.
    var steps: [Step]? { didSet { if steps != oldValue { parts = steps.map(Self.parts) ?? [] } } }
    /// The same, parted by what the agent said between its actions. A single part when it said nothing.
    private(set) var parts: [WorkPart] = []
    /// Those that are here are not the whole of what the server has: an answer that has just ended, or one that was never asked for.
    @ObservationIgnored var needsSteps = true
    /// The steps are unfolded.
    var isExpanded = false
    /// The parts that are, when what the agent said shows between them: by their first step.
    var expanded: Set<Int> = []
    /// The user has just folded or unfolded something here: the list looks at it, once.
    @ObservationIgnored var isTouched = false
    /// The words of its voice note are unfolded, or its mission.
    var isUnfolded = false
    /// How many sub-agents it started.
    private(set) var agentCount = 0
    /// It waits for the end of an answer that is being written.
    private(set) var canJoin = false
    /// The cards that came under what the agent had just said: they stay there until it says something else.
    private var under: Set<String> = []
    /// In a sub-agent: what the agent says between its actions shows, whatever the user chose for the others.
    let saysAll: Bool

    /// `blocks` were parsed away from the main thread. `written` is what an answer under way already says.
    init(_ content: Content, blocks: [MarkdownBlock], written: String = "", saysAll: Bool = false) {
        self.saysAll = saysAll
        id = content.message.id
        message = content.message
        delivery = content.delivery
        pendingAnswers = content.answers
        guard message.role == .agent else { return }
        answer = message.isUnderWay ? AnswerText(writing: written) : AnswerText(finished: blocks)
    }

    enum WorkPart: Identifiable, Equatable {
        case actions([Step])
        case said(Step, [MarkdownBlock])

        var id: Int {
            switch self {
            case .actions(let steps): steps[0].n
            case .said(let step, _): step.n
            }
        }
    }

    private static func parts(_ steps: [Step]) -> [WorkPart] {
        steps.reduce(into: []) { parts, step in
            if step.kind == .text {
                parts.append(.said(step, MarkdownParser.blocks(step.detail.isEmpty ? step.label : step.detail)))
            } else if case .actions(let others) = parts.last {
                parts[parts.count - 1] = .actions(others + [step])
            } else {
                parts.append(.actions([step]))
            }
        }
    }

    /// What the database says of a message.
    struct Content: Equatable, Sendable {
        var message: Message
        var delivery = Delivery.received
        var answers: [String: MessageThread.Answer] = [:]
    }

    func update(_ content: Content, blocks: [MarkdownBlock]) {
        let wasUnderWay = message.isUnderWay, known = message.blocks.map(\.id)
        (message, delivery, pendingAnswers) = (content.message, content.delivery, content.answers)
        guard let answer, message.role == .agent else { return }
        if message.isUnderWay {
            if !wasUnderWay { self.answer = AnswerText() }  // it runs again
            if !answer.isEmpty { under.formUnion(message.blocks.map(\.id).filter { !known.contains($0) }) }
        } else if wasUnderWay {
            under = []
            // Over for a while: this device only hears of it now, and nobody is watching it being written.
            let isOld = message.endedAt.map { Date.now.timeIntervalSince($0) > 5 } ?? false
            if isOld || !answer.finish(message.text, blocks) { self.answer = AnswerText(finished: blocks) }
        } else if answer.blocks.map(\.content) != blocks {
            self.answer = AnswerText(finished: blocks)
        }
    }

    /// What the agent is writing.
    func follow(_ text: String) {
        if answer?.follow(text) == true { under = [] }
    }

    /// The cards that the agent waited for in the middle of its work, and that are closed: what it says since then comes after them.
    var past: [RowID.Part] {
        guard let answer else { return [] }
        let waited = message.blocks.filter { !$0.open && ["question", "phone", "approval"].contains($0.type) }
        return waited.filter { answer.isEmpty || !under.contains($0.id) }.map { .block($0.id) }
    }

    /// Its text is still coming on screen.
    var isWriting: Bool { answer?.isWriting == true }
    /// As they are read, without the marks of an answer.
    var words: String { answer?.blocks.map(\.content).words ?? message.words }

    /// Says whether they changed.
    func show(_ pictures: [File]) -> Bool {
        guard album != pictures else { return false }
        album = pictures
        return true
    }

    func show(agents count: Int) -> Bool {
        guard agentCount != count else { return false }
        agentCount = count
        return true
    }

    func show(canJoin: Bool) -> Bool {
        guard self.canJoin != canJoin else { return false }
        self.canJoin = canJoin
        return true
    }

    /// What the agent said between its actions, when the user wants to see it.
    var hasAsides: Bool { (saysAll || Preferences.showsAsides) && parts.contains { if case .said = $0 { true } else { false } } }

    var actionCount: Int {
        message.isUnderWay ? steps?.count { $0.kind != .text } ?? 0 : message.actions ?? 0
    }

    /// Newest first, like the list: the end of an answer comes before its beginning.
    var ids: [RowID] {
        var parts: [RowID.Part] = []
        if message.isHidden {
            guard case .refused = delivery else { return [] }
            parts = [.refusal]
        } else if message.sender != nil {
            parts = [.mission]
        } else if message.kind == .event {
            parts = [.event]
        } else if let answer {
            if actionCount > 0 || hasAsides { parts.append(.work) }
            let past = past
            parts += past
            if !message.isReminder { parts += (0..<Self.textRows(answer)).map(RowID.Part.text) }
            parts += files + message.blocks.map { .block($0.id) }.filter { !past.contains($0) }
            if [.failed, .stopped, .interrupted].contains(message.status) { parts.append(.outcome) }
            if agentCount > 0 { parts.append(.agents) }
            if hasActions { parts.append(.actions) }
        } else {
            if message.shared?.isEmpty == false { parts.append(.shared) }
            parts += files
            if !message.text.isEmpty || (parts.isEmpty && message.files.isEmpty) { parts.append(.bubble) }
            if case .refused = delivery { parts.append(.refusal) }
            if canJoin { parts.append(.join) }
        }
        if message.fresh == true { parts.insert(.wave, at: 0) }
        return parts.reversed().map { RowID(message: id, part: $0) }
    }

    /// The row of buttons under an answer that is over. On the iPhone it also has the menu, whatever the end was.
    var hasActions: Bool {
        guard let answer, message.sender == nil, message.kind != .event, !message.isReport, !answer.isWriting else { return false }
        #if os(iOS)
        if [.failed, .stopped, .interrupted].contains(message.status) { return true }
        #endif
        return message.status == .done && !message.text.isEmpty
    }

    /// Where the message itself begins, under its wave.
    var beginning: RowID.Part? { ids.last { $0.part != .wave }?.part }

    private var files: [RowID.Part] {
        (album.isEmpty ? [] : [.album]) + message.looseFiles.filter { $0.kind != .image || $0.isDeleted }.map { .file($0.id) }
    }

    /// While an answer is written, it has empty rows in advance, without any height: a new block fills one. To insert a row
    /// each time costs the table more than a frame.
    private static func textRows(_ answer: AnswerText) -> Int {
        answer.isWriting ? (answer.blocks.count / 16 + 1) * 16 : answer.blocks.count
    }

    func isEmpty(_ part: RowID.Part) -> Bool {
        guard case .text(let block) = part, let answer else { return false }
        return block >= max(answer.blocks.count, 1)
    }

    /// It has no height until some text comes in it.
    func waitsForText(_ part: RowID.Part) -> Bool {
        guard case .text(let block) = part, block > 0, let answer, answer.isWriting else { return false }
        return block >= answer.firstBlocks
    }

    /// The end of the text being written, which is where it grows.
    var writingID: RowID {
        RowID(message: id, part: .text(max((answer?.blocks.count ?? 1) - 1, 0)))
    }

    /// Rows of the same kind are drawn by the same views, which only change their content.
    func kind(_ part: RowID.Part) -> String {
        switch part {
        case .bubble: return "bubble"
        case .text(let block):
            guard let answer, block < answer.blocks.count else { return "other" }
            return switch answer.blocks[block].content {
            case .paragraph: "paragraph"
            case .heading: "heading"
            case .list: "list"
            case .code: "code"
            case .table: "table"
            default: "other"
            }
        default: return "part"
        }
    }

    static let kinds = ["bubble", "paragraph", "heading", "list", "code", "table", "other", "part"]

    /// Colors the code before it comes on screen.
    func prepare(_ part: RowID.Part) {
        guard case .text(let block) = part, let answer, block < answer.blocks.count,
              case .code(let language, let code) = answer.blocks[block].content, !language.isEmpty else { return }
        Task { _ = await CodeHighlighter.shared.pieces(code, language: language) }
    }
}

extension Message {
    /// An answer that is not over, even if its work has not begun.
    var isUnderWay: Bool { role == .agent && (status == .running || status == .queued) }

    /// Not a line in small letters, such as an event.
    var isAnswer: Bool { role == .agent && kind == .chat }

    /// Its block says all of its text.
    var isReminder: Bool { blocks.contains { $0.type == "reminder" } }

    /// Those that none of its blocks shows.
    var looseFiles: [File] {
        guard !files.isEmpty, !blocks.isEmpty else { return files }
        let shown = blocks.flatMap { if case .album(let album) = $0.content { album.files } else { [String]() } }
        return files.filter { !shown.contains($0.id) }
    }
}

/// Draws any row of the list. Each part has its view in a file of its own.
struct MessageRowView: View {
    static let margin: CGFloat = 16
    let row: MessageRow
    let part: RowID.Part
    let width: CGFloat
    let model: ChatModel
    let openLink: (URL) -> OpenURLAction.Result
    /// The height that this row asks for, when it changes by itself.
    let onResize: (CGFloat) -> Void

    var body: some View {
        content
            .foregroundStyle(Palette.text)
            .environment(\.contentWidth, width - 2 * Self.margin)
            .environment(\.isIncognito, model.isIncognito)
            .environment(\.openURL, OpenURLAction(handler: openLink))
            .environment(model.client)
            .padding(.horizontal, Self.margin)
            // Never below: the last block stops being the last one, and would shrink.
            .padding(.top, isFirst ? 16 : 0)
    }

    private var isFirst: Bool { row.beginning == part }

    @ViewBuilder private var content: some View {
        switch part {
        case .bubble:
            MessageBubble(row: row)
        case .text(let block):
            if let answer = row.answer { AnswerBlockView(answer, block: block, margin: Self.margin) }
        default:
            // Its height follows its content: a card that unfolds needs nothing from the list.
            partView
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { onResize($0 + (isFirst ? 16 : 0)) }
        }
    }

    @ViewBuilder private var partView: some View {
        switch part {
        case .wave: FreshStart(date: row.message.createdAt)
        case .shared: SharedTextView(text: row.message.shared ?? "")
        case .event: EventLine(text: row.message.words)
        case .refusal: RefusalView(row: row, model: model)
        case .join: JoinButton(row: row, model: model)
        case .work: WorkView(row: row, model: model)
        case .outcome: OutcomeView(row: row, model: model)
        case .agents: SubAgentsLine(row: row, model: model)
        case .mission: MissionView(row: row, model: model)
        case .actions: AnswerActions(row: row, model: model)
        case .album: PicturesRow(row: row, model: model)
        case .file(let id):
            if let file = row.message.files.first(where: { $0.id == id }) {
                if file.kind == .voice, row.message.role == .user, !file.isDeleted {
                    VoiceNoteRow(file: file, row: row, model: model)
                } else {
                    FileRow(file: file, row: row, model: model)
                }
            }
        case .block(let id):
            if let block = row.message.blocks.first(where: { $0.id == id }) { BlockRow(block: block, row: row, model: model) }
        case .bubble, .text: EmptyView()
        }
    }
}
