import SubaCore
import SubaUI
import SwiftUI

/// A row of the list: a message of the user, or one block of an answer.
struct RowID: Hashable {
    let message: String
    let block: Int
}

/// A message on screen, with its Markdown.
@MainActor
final class MessageRow {
    let message: Message
    let answer: AnswerText?

    init(_ message: Message, writing: AnswerText? = nil) {
        self.message = message
        answer = writing
    }

    /// `blocks` were parsed away from the main thread.
    init(_ message: Message, blocks: [MarkdownBlock]) {
        self.message = message
        answer = message.role == .agent ? AnswerText(finished: blocks) : nil
    }

    /// Newest first, like the list: the end of an answer comes before its beginning.
    var ids: [RowID] {
        (0..<max(answer?.blocks.count ?? 1, 1)).reversed().map { RowID(message: message.id, block: $0) }
    }

    /// Rows of the same kind are drawn by the same views, which only change their content.
    func kind(_ block: Int) -> String {
        guard let answer else { return "bubble" }
        guard block < answer.blocks.count else { return "other" }
        return switch answer.blocks[block].content {
        case .paragraph: "paragraph"
        case .heading: "heading"
        case .list: "list"
        case .code: "code"
        case .table: "table"
        default: "other"
        }
    }

    /// Colors the code before it comes on screen.
    func prepare(_ block: Int) {
        guard let answer, block < answer.blocks.count, case .code(let language, let code) = answer.blocks[block].content,
              !language.isEmpty else { return }
        Task { _ = await CodeHighlighter.shared.pieces(code, language: language) }
    }
}

struct MessageRowView: View {
    static let margin: CGFloat = 16
    let row: MessageRow
    let block: Int
    let width: CGFloat
    let openLink: (URL) -> OpenURLAction.Result

    var body: some View {
        Group {
            if let answer = row.answer {
                AnswerBlockView(answer, block: block, margin: Self.margin)
            } else {
                BubbleView(row.message.text)
            }
        }
        .foregroundStyle(Palette.text)
        .environment(\.contentWidth, width - 2 * Self.margin)
        .environment(\.openURL, OpenURLAction(handler: openLink))
        .padding(.horizontal, Self.margin)
        // Never below: the last block stops being the last one, and would shrink.
        .padding(.top, block == 0 ? 16 : 0)
    }
}
