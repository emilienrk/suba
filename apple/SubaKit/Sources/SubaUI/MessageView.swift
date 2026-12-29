import SubaCore
import SwiftUI

extension EnvironmentValues {
    /// The width between the margins of the conversation.
    @Entry public var contentWidth: CGFloat = 358
    /// What the user says is not in the blue of the others.
    @Entry public var isIncognito = false
    var bubble: (fill: Color, words: Color) { isIncognito ? (Palette.text, Palette.incognito) : (Palette.accent, .white) }
    /// How far a wide table or a long line of code may run over the margins.
    @Entry var bleed: CGFloat = 0
    /// What the agent wrote is over. A text that can be selected takes longer to draw.
    @Entry var isSelectable = false
}

extension View {
    /// Around a `Text` only: what is inside is drawn anew when the answer ends. The list of the Mac has its own way.
    @ViewBuilder func selectable(_ isOn: Bool) -> some View {
        #if os(iOS)
        if isOn { textSelection(.enabled) } else { self }
        #else
        self
        #endif
    }
}

/// What the user wrote.
public struct BubbleView: View {
    @Environment(\.contentWidth) private var width
    @Environment(\.bubble) private var bubble
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.body)
            .lineHeight(.multiple(factor: 1.45))
            .foregroundStyle(bubble.words)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(bubble.fill, in: .rect(
                topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20))
            .frame(maxWidth: width * 0.81, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// One block of what an agent wrote: the whole width, without a bubble. The list has a row for each block, so that a long
/// answer costs no more to scroll through than a short one.
public struct AnswerBlockView: View {
    private let answer: AnswerText
    private let index: Int
    private let margin: CGFloat

    /// `margin` is the space on both sides that this view may draw over.
    public init(_ answer: AnswerText, block index: Int, margin: CGFloat) {
        self.answer = answer
        self.index = index
        self.margin = margin
    }

    public var body: some View {
        if index < answer.blocks.count {
            // Only the last block reads `tail`, or every block would be drawn again at each frame.
            let isLast = index == answer.blocks.count - 1, content = answer.blocks[index].content
            BlockView(block: content, tail: isLast ? answer.tail : .init(), isWriting: isLast && answer.isWriting)
                .padding(.top, index == 0 ? 0 : content.spaceAbove)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.bleed, margin)
                .environment(\.isSelectable, !answer.isWriting)
        } else if answer.isWriting {
            ThinkingView()
        }
    }
}

/// Something that an agent said, and that is over: drawn as its answer is.
public struct SaidView: View {
    private let blocks: [MarkdownBlock]
    private let margin: CGFloat

    public init(_ blocks: [MarkdownBlock], margin: CGFloat) {
        (self.blocks, self.margin) = (blocks, margin)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                BlockView(block: blocks[index]).padding(.top, index == 0 ? 0 : blocks[index].spaceAbove)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.bleed, margin)
        .environment(\.isSelectable, true)
    }
}

private struct ThinkingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBright = false

    var body: some View {
        Text("Réfléchit…", bundle: .module)
            .font(.subheadline)
            .foregroundStyle(Palette.muted)
            .opacity(reduceMotion || isBright ? 1 : 0.35)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(), value: isBright)
            .onAppear { isBright = true }
            .frame(maxWidth: .infinity, minHeight: 25, alignment: .leading)
    }
}
