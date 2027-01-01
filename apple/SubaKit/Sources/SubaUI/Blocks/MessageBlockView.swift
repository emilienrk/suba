import SubaCore
import SwiftUI

/// What the blocks ask of the conversation that shows them. No view here reaches the network, the database or the calendar.
public struct BlockActions {
    public enum PictureSize: Sendable { case preview, whole }

    /// A copy on the disk. For a preview, the whole file when the server has no smaller one.
    public typealias Picture = @MainActor (File, PictureSize) async throws -> URL

    let answer: @MainActor (Block, BlockAnswer) async throws -> Void
    let perform: @MainActor (Block, Block.PhoneRequest) async throws -> Void
    let picture: Picture
    let retry: @MainActor (Block) -> Void
    let discard: @MainActor (Block) -> Void
    let onFold: @MainActor () -> Void
    let drafts: BlockDrafts

    /// - `answer` puts the answer in the outbox, or sends it at once: a secret, whose value stays nowhere, the refusal of what
    ///   the iPhone was asked, and an approval. It throws when the answer did not leave, and the block says so.
    /// - `perform` does what the user approved, then answers. After an error, the user may approve again.
    /// - `retry` and `discard` are for an answer that the server refused.
    /// - `onFold` is told just before the user folds or unfolds a card.
    public init(
        drafts: BlockDrafts, answer: @escaping @MainActor (Block, BlockAnswer) async throws -> Void,
        perform: @escaping @MainActor (Block, Block.PhoneRequest) async throws -> Void, picture: @escaping Picture,
        retry: @escaping @MainActor (Block) -> Void, discard: @escaping @MainActor (Block) -> Void,
        onFold: @escaping @MainActor () -> Void = {}
    ) {
        self.drafts = drafts
        self.answer = answer
        self.perform = perform
        self.picture = picture
        self.retry = retry
        self.discard = discard
        self.onFold = onFold
    }
}

/// What is typed in the blocks of a conversation and not sent yet, in memory only. The list builds its rows again as they come
/// back on screen: kept in a view, a half-filled form would be lost. Never a secret.
@MainActor
public final class BlockDrafts {
    var forms: [String: FormDraft] = [:]
    var replies: [String: String] = [:]
    /// The closed cards that the user wants whole.
    var unfolded: Set<String> = []

    public init() {}
}

/// A block of a message, in any of its states. Its height only depends on what is given here, on the width and on the size of
/// the text: nothing that it loads or that happens inside changes it, but the user who unfolds a card that is closed.
public struct MessageBlockView: View {
    public enum Delivery: Sendable {
        /// Nothing was answered, or the server has it.
        case settled
        /// In the outbox. `block` is then `block.answered(answer)`.
        case waiting
        case refused
    }

    private let row: BlockRow

    /// `files` are those of the message.
    public init(_ block: Block, files: [File] = [], delivery: Delivery = .settled, isConnected: Bool, actions: BlockActions) {
        row = BlockRow(block: block, content: block.content, files: files, delivery: delivery, isConnected: isConnected, actions: actions)
    }

    public var body: some View {
        // What is typed or checked must not pass to the next block that a reused row shows.
        row.id(row.block.id).foregroundStyle(Palette.text)
    }
}

private struct BlockRow: View {
    let block: Block
    let content: Block.Content
    let files: [File]
    let delivery: MessageBlockView.Delivery
    let isConnected: Bool
    let actions: BlockActions
    /// What was just answered, until the conversation gives it back.
    @State private var given: BlockAnswer?
    @State private var failed: BlockAnswer?
    /// Null: as `BlockDrafts` has it.
    @State private var unfolds: Bool?

    private var isUnfolded: Bool { unfolds ?? actions.drafts.unfolded.contains(block.id) }

    var body: some View {
        // Not when it was refused: the user has to see what « Réessayer » would send.
        let summary = delivery == .refused ? nil : CardSummary(block, content, isWaiting: delivery == .waiting)
        VStack(alignment: .leading, spacing: 0) {
            if let summary {
                FoldButton(summary: summary, isUnfolded: isUnfolded, action: fold)
                if isUnfolded { view.padding(.top, 8) }
            } else {
                view
            }
            if delivery == .refused { refusal }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: block) { given = nil }
        .sensoryFeedback(.error, trigger: failed) { $1 != nil }
    }

    @ViewBuilder private var view: some View {
        let sending = Sending(answer: given, failed: failed, isWaiting: delivery == .waiting, send: send)
        switch content {
        case .checklist(let list):
            ChecklistView(list: list, block: block, isWaiting: delivery == .waiting) { answer in
                Task { try? await actions.answer(block, answer) }
            }
        case .buttons(let buttons):
            OptionsView(options: buttons.options, block: block, sending: sending, fill: Palette.card)
        case .question(let question):
            QuestionView(question: question, block: block, sending: sending, drafts: actions.drafts)
        case .form(let form):
            FormView(form: form, block: block, sending: sending, drafts: actions.drafts)
        case .album(let album):
            let pictures = album.files.compactMap { id in files.first { $0.id == id && !$0.isDeleted } }
            if pictures.isEmpty {
                WordsView(text: block.text)
            } else {
                AlbumView(pictures, caption: album.caption, picture: actions.picture)
            }
        case .chart(let chart) where chart.kind != .unknown:
            ChartView(chart).card()
        case .secret(let secret):
            SecretView(secret: secret, block: block, isConnected: isConnected) { try await actions.answer(block, .secret($0)) }
        case .phone(let request) where request.action != .unknown:
            PhoneView(request: request, block: block, isConnected: isConnected, approve: { try await actions.perform(block, request) },
                      refuse: { try await actions.answer(block, .refused) })
        case .approval(let approval):
            ApprovalView(approval: approval, block: block, isConnected: isConnected) { try await actions.answer(block, $0) }
        case .reminder(let reminder):
            ReminderView(reminder: reminder)
        default:
            WordsView(text: block.text)
        }
    }

    private func fold() {
        let isUnfolded = !isUnfolded
        actions.onFold()
        if isUnfolded { actions.drafts.unfolded.insert(block.id) } else { actions.drafts.unfolded.remove(block.id) }
        unfolds = isUnfolded
    }

    private func send(_ answer: BlockAnswer) {
        guard given == nil else { return }
        (given, failed) = (answer, nil)
        Task {
            do {
                try await actions.answer(block, answer)
            } catch {
                (given, failed) = (nil, answer)
                AccessibilityNotification.Announcement(String(localized: "Pas envoyé", bundle: .module)).post()
            }
        }
    }

    private var refusal: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { refusalParts }
            VStack(alignment: .leading, spacing: 0) { refusalParts }
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
    }

    @ViewBuilder private var refusalParts: some View {
        Text("\(Image(systemName: "exclamationmark.circle")) Refusé", bundle: .module).foregroundStyle(Palette.danger).frame(minHeight: Touch.size)
        Button { actions.retry(block) } label: { Text("Réessayer", bundle: .module).frame(minHeight: Touch.size).contentShape(.rect) }
            .foregroundStyle(Palette.link)
        Button { actions.discard(block) } label: { Text("Supprimer", bundle: .module).frame(minHeight: Touch.size).contentShape(.rect) }
            .foregroundStyle(Palette.link)
    }
}

/// An answer on its way.
struct Sending {
    let answer: BlockAnswer?
    /// It did not leave, and the user may answer again.
    let failed: BlockAnswer?
    /// In the outbox.
    let isWaiting: Bool
    let send: (BlockAnswer) -> Void
}

/// A block of a type that this version does not know, in the words of the server.
private struct WordsView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .lineHeight(.multiple(factor: 1.35))
            .fixedSize(horizontal: false, vertical: true)
            .card()
    }
}
