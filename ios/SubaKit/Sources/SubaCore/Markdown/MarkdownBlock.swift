import Foundation

/// What the app knows how to draw. The text inside carries its style as `inlinePresentationIntent` and `link`.
public indirect enum MarkdownBlock: Equatable, Sendable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case list(MarkdownList)
    case quote([MarkdownBlock])
    case code(language: String, text: String)
    case table(MarkdownTable)
    case image(source: String, alt: String)
    case rule
}

public struct MarkdownList: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// Null when the item has no box.
        public var isDone: Bool?
        public var blocks: [MarkdownBlock]
    }

    /// The first number, or null for bullets.
    public var start: Int?
    public var items: [Item]
}

public struct MarkdownTable: Equatable, Sendable {
    public enum Alignment: Sendable { case leading, center, trailing }

    /// One for each column. A column of numbers is trailing when the source does not say.
    public var alignments: [Alignment]
    public var header: [AttributedString]
    public var rows: [[AttributedString]]
}

extension [MarkdownBlock] {
    /// What is read, without its marks.
    public var words: String { map(\.words).filter { !$0.isEmpty }.joined(separator: "\n\n") }
}

extension MarkdownBlock {
    var words: String {
        switch self {
        case .paragraph(let text), .heading(_, let text): String(text.characters)
        case .list(let list):
            list.items.enumerated().map { index, item in
                let mark = item.isDone.map { $0 ? "☑" : "☐" } ?? list.start.map { "\($0 + index)." } ?? "•"
                return "\(mark) \(item.blocks.words)"
            }.joined(separator: "\n")
        case .quote(let blocks): blocks.words
        case .code(_, let text): text
        case .table(let table): ([table.header] + table.rows).map { $0.map { String($0.characters) }.joined(separator: "\t") }.joined(separator: "\n")
        case .image(_, let alt): alt
        case .rule: ""
        }
    }
}
