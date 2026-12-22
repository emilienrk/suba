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
