import SubaCore
import SwiftUI

struct CodeView: View {
    let language: String
    let text: String
    let isWriting: Bool
    @Environment(\.contentWidth) private var width
    @Environment(\.isSelectable) private var isSelectable
    /// The width of a character, a little over.
    @ScaledMetric(relativeTo: .footnote) private var advance: CGFloat = 8
    @State private var colored: [AttributedString]?

    init(language: String, text: String, isWriting: Bool) {
        self.language = language
        self.text = text
        self.isWriting = isWriting
        if !isWriting, let pieces = CodeHighlighter.shared.known(text, language: language) {
            _colored = State(initialValue: Self.colored(pieces))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language.isEmpty ? String(localized: "Code", bundle: .module) : language)
                    .foregroundStyle(Palette.muted)
                Spacer()
                CopyButton(text: text)
            }
            .font(.footnote)
            .padding(.leading, 14)
            Group {
                if isWide {
                    ScrollView(.horizontal) { code }
                        .contentMargins(.horizontal, 14, for: .scrollContent)
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                } else {
                    code.padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.bottom, 12)
        }
        .background(Palette.card, in: .rect(cornerRadius: 14))
        .clipShape(.rect(cornerRadius: 14))
        .task(id: isWriting) {
            guard !isWriting, colored == nil, !language.isEmpty,
                  let pieces = await CodeHighlighter.shared.pieces(text, language: language) else { return }
            colored = Self.colored(pieces)
        }
    }

    private var code: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chunks.indices, id: \.self) { Text(chunks[$0]).selectable(isSelectable) }
        }
        .font(.system(.footnote, design: .monospaced))
        .lineHeight(.multiple(factor: 1.5))
        .fixedSize()
    }

    private var isWide: Bool {
        let longest = text.utf8.split(separator: UInt8(ascii: "\n")).map(\.count).max() ?? 0
        return CGFloat(longest) * advance > width - 28
    }

    /// Long code is drawn by pieces, so that a new line only lays out the last one.
    private var chunks: [AttributedString] {
        if let colored { return colored }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return stride(from: 0, to: lines.count, by: Self.chunk).map {
            AttributedString(lines[$0..<min($0 + Self.chunk, lines.count)].joined(separator: "\n"))
        }
    }

    private static let chunk = 30

    /// The same pieces as without colors: the height does not change when they come.
    private static func colored(_ pieces: [CodePiece]) -> [AttributedString] {
        var chunks = [AttributedString()], line = 0
        for piece in pieces {
            var style = AttributeContainer()
            style.foregroundColor = piece.kind.color
            for (index, part) in piece.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 {
                    line += 1
                    if line % chunk == 0 { chunks.append(AttributedString()) } else { chunks[chunks.count - 1] += "\n" }
                }
                chunks[chunks.count - 1] += AttributedString(String(part), attributes: style)
            }
        }
        return chunks
    }
}

extension CodePiece.Kind {
    fileprivate var color: Color {
        switch self {
        case .plain: Palette.text
        case .keyword: Palette.codeKeyword
        case .string: Palette.codeString
        case .number: Palette.codeNumber
        case .comment: Palette.muted
        case .name: Palette.codeName
        }
    }
}

private struct CopyButton: View {
    let text: String
    @State private var isDone = false

    var body: some View {
        Button {
            Clipboard.copy(text)
            isDone = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isDone ? "checkmark" : "square.on.square").contentTransition(.symbolEffect(.replace))
                Text(isDone ? "Copié" : "Copier", bundle: .module)
            }
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 14)
            .frame(minHeight: Touch.size)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.success, trigger: isDone) { $1 }
        .task(id: isDone) {
            guard isDone, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isDone = false
        }
    }
}
