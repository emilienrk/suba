import SubaCore
import SwiftUI

extension MarkdownBlock {
    var spaceAbove: CGFloat {
        switch self {
        case .heading(let level, _): level <= 2 ? 22 : 18
        case .code, .table, .image: 12
        case .rule: 18
        default: 10
        }
    }
}

struct BlockView: View {
    let block: MarkdownBlock
    var tail = AnswerText.Tail()
    var isWriting = false
    var depth = 0

    var body: some View {
        switch block {
        case .paragraph(let text):
            InlineView(text: text, tail: tail)
        case .heading(let level, let text):
            InlineView(text: text, tail: tail, font: level == 1 ? .title2 : level == 2 ? .title3 : .headline, factor: 1.25)
                .fontWeight(level == 1 ? .bold : .semibold)
                .accessibilityAddTraits(.isHeader)
        case .list(let list):
            ListView(list: list, tail: tail, isWriting: isWriting, depth: depth)
        case .quote(let blocks):
            BlocksView(blocks: blocks, tail: tail, isWriting: isWriting, depth: depth)
                .foregroundStyle(Palette.muted)
                .padding(.leading, 15)
                .overlay(alignment: .leading) { Capsule().fill(Palette.line).frame(width: 3) }
        case .code(let language, let text):
            CodeView(language: language, text: text, isWriting: isWriting)
        case .table(let table):
            TableView(table: table)
        case .image(let source, let alt):
            ImageView(source: source, alt: alt)
        case .rule:
            Rectangle().fill(Palette.line).frame(height: 1).padding(.bottom, 8)
        }
    }
}

/// Blocks inside a quote or an item, where nothing may run over the margins.
struct BlocksView: View {
    let blocks: [MarkdownBlock]
    var tail = AnswerText.Tail()
    var isWriting = false
    var depth = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                let isLast = index == blocks.count - 1
                BlockView(block: blocks[index], tail: isLast ? tail : .init(), isWriting: isLast && isWriting, depth: depth)
                    .padding(.top, index == 0 ? 0 : blocks[index].isList ? 4 : 8)
            }
        }
        .environment(\.bleed, 0)
    }
}

extension MarkdownBlock {
    fileprivate var isList: Bool { if case .list = self { true } else { false } }
}

private struct ListView: View {
    let list: MarkdownList
    let tail: AnswerText.Tail
    let isWriting: Bool
    let depth: Int
    @ScaledMetric private var markWidth: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(list.items.indices, id: \.self) { index in
                let item = list.items[index], isLast = index == list.items.count - 1
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark(item, index: index)
                        .frame(minWidth: markWidth, alignment: list.start == nil ? .center : .trailing)
                    BlocksView(blocks: item.blocks, tail: isLast ? tail : .init(), isWriting: isLast && isWriting, depth: depth + 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func mark(_ item: MarkdownList.Item, index: Int) -> some View {
        if let isDone = item.isDone {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isDone ? Palette.accent : Palette.muted)
                .accessibilityLabel(Text(isDone ? "Fait" : "À faire", bundle: .module))
        } else if let start = list.start {
            Text(verbatim: "\(start + index).").monospacedDigit().foregroundStyle(Palette.muted)
        } else {
            // Drawn on the line of the text, whose height it must not change.
            Text(verbatim: "\u{200B}")
                .overlay {
                    Group {
                        if depth == 1 { Circle().strokeBorder(lineWidth: 1.4) } else { Circle() }
                    }
                    .foregroundStyle(Palette.muted)
                    .frame(width: 6, height: 6)
                }
                .accessibilityHidden(true)
        }
    }
}

struct InlineView: View {
    let text: AttributedString
    var tail = AnswerText.Tail()
    var font = Font.body
    var factor: CGFloat = 1.45
    @Environment(\.isSelectable) private var isSelectable

    var body: some View {
        if hasCode {
            line.backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { Path(codeIn: layouts, $0).fill(Palette.field) }
            }
        } else {
            line
        }
    }

    private var line: some View {
        words
            .font(font)
            .lineHeight(.multiple(factor: factor))
            .tint(Palette.link)
            .fixedSize(horizontal: false, vertical: true)
            .selectable(isSelectable)
    }

    fileprivate nonisolated static let boxPadding: CGFloat = 2.5

    private var hasCode: Bool {
        text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }
    }

    private var words: Text {
        let styled = styled
        guard hasCode else { return Text(styled) }
        var words = Text(verbatim: "")
        for (intent, range) in styled.runs[\.inlinePresentationIntent] {
            let piece = Text(AttributedString(styled[range]))
            words = intent?.contains(.code) == true
                ? Text("\(words)\(piece.customAttribute(CodeAttribute()))") : Text("\(words)\(piece)")
        }
        return words
    }

    private var styled: AttributedString {
        var text = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            text[run.range].font = font.monospaced().scaled(by: 0.88)
            // Room for the box, which would touch the words around it.
            let last = text.characters.index(before: run.range.upperBound)
            text[last..<run.range.upperBound].kern = Self.boxPadding
            if run.range.lowerBound > text.startIndex {
                let before = text.characters.index(before: run.range.lowerBound)
                text[before..<run.range.lowerBound].kern = Self.boxPadding
            }
        }
        var end = text.endIndex
        for (length, opacity) in [(tail.hidden, 0)] + zip(0..<3, [0.2, 0.5, 0.8]).map({ (min(4, tail.fading - $0 * 4), $1) }) where length > 0 {
            let start = text.characters.index(end, offsetBy: -length, limitedBy: text.startIndex) ?? text.startIndex
            for run in text[start..<end].runs {
                let color: Color = run.link == nil ? .primary : Palette.link
                text[run.range].foregroundColor = color.opacity(opacity)
            }
            end = start
        }
        return text
    }
}

private struct CodeAttribute: TextAttribute {}

/// The boxes behind code. `backgroundColor` only draws sharp rectangles, and a `TextRenderer` waits for the GPU whenever the
/// text changes: 100 ms at a time in a measure.
extension Path {
    fileprivate init(codeIn layouts: [Text.LayoutKey.AnchoredLayout], _ geometry: GeometryProxy) {
        self.init()
        for anchored in layouts {
            let origin = geometry[anchored.origin]
            for line in anchored.layout {
                var box: CGRect?
                for run in line {
                    if run[CodeAttribute.self] != nil {
                        let bounds = run.typographicBounds
                        let part = CGRect(x: bounds.origin.x, y: bounds.origin.y - bounds.ascent, width: bounds.width,
                                          height: bounds.ascent + bounds.descent)
                        box = box.map { $0.union(part) } ?? part
                    } else if let full = box {
                        addRoundedBox(full, from: origin)
                        box = nil
                    }
                }
                if let box { addRoundedBox(box, from: origin) }
            }
        }
    }

    private mutating func addRoundedBox(_ box: CGRect, from origin: CGPoint) {
        // On the right, the padding is already in the width, as the kerning of the last character.
        let padding = InlineView.boxPadding
        addRoundedRect(in: CGRect(x: origin.x + box.minX - padding, y: origin.y + box.minY - 1.5,
                                  width: box.width + padding, height: box.height + 3),
                       cornerSize: CGSize(width: 5, height: 5), style: .continuous)
    }
}

private struct ImageView: View {
    let source: String
    let alt: String

    var body: some View {
        // The frame never depends on the picture: a row that grows once loaded would push what is being read.
        AsyncImage(url: URL(string: source)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                VStack(spacing: 8) {
                    Image(systemName: phase.error == nil ? "photo" : "photo.badge.exclamationmark").font(.title2)
                    if !alt.isEmpty { Text(alt).font(.footnote).multilineTextAlignment(.center) }
                }
                .foregroundStyle(Palette.muted)
                .padding()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background(Palette.card)
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityLabel(alt)
    }
}
