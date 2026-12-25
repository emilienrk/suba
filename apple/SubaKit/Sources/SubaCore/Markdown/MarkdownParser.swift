import Foundation
import Markdown

public enum MarkdownParser {
    public static func blocks(_ source: String) -> [MarkdownBlock] {
        parse(source).blocks
    }

    /// Also gives the line, from 0, where the last block begins: what comes before it can no longer change.
    static func parse(_ source: String) -> (blocks: [MarkdownBlock], lastLine: Int) {
        // Smart options would rewrite quotes and dashes that the agent wrote on purpose.
        let document = Document(parsing: source, options: [.disableSmartOpts])
        let children = Array(document.blockChildren)
        return (children.compactMap(block), (children.last?.range?.lowerBound.line ?? 1) - 1)
    }

    private static func block(_ markup: any BlockMarkup) -> MarkdownBlock? {
        switch markup {
        case let paragraph as Paragraph:
            if paragraph.childCount == 1, let image = paragraph.child(at: 0) as? Image {
                return .image(source: image.source ?? "", alt: image.plainText)
            }
            return .paragraph(text(paragraph))
        case let heading as Heading:
            return .heading(level: heading.level, text(heading))
        case let list as UnorderedList:
            return .list(MarkdownList(start: nil, items: list.listItems.map(item)))
        case let list as OrderedList:
            return .list(MarkdownList(start: Int(list.startIndex), items: list.listItems.map(item)))
        case let quote as BlockQuote:
            return .quote(quote.blockChildren.compactMap(block))
        case let code as CodeBlock:
            return .code(language: code.language ?? "", text: code.code.trimmingSuffix("\n"))
        case let table as Table:
            return .table(self.table(table))
        case is ThematicBreak:
            return .rule
        case let html as HTMLBlock:
            return .paragraph(AttributedString(html.rawHTML.trimmingSuffix("\n")))
        default:
            return nil
        }
    }

    private static func item(_ item: ListItem) -> MarkdownList.Item {
        MarkdownList.Item(isDone: item.checkbox.map { $0 == .checked }, blocks: item.blockChildren.compactMap(block))
    }

    private static func table(_ table: Table) -> MarkdownTable {
        let header = Array(table.head.cells.map { text($0) })
        let rows = Array(table.body.rows.map { row in Array(row.cells.map { text($0) }) })
        let alignments = header.indices.map { column -> MarkdownTable.Alignment in
            switch column < table.columnAlignments.count ? table.columnAlignments[column] : nil {
            case .left: return .leading
            case .center: return .center
            case .right: return .trailing
            case nil:
                let cells = rows.compactMap { column < $0.count ? String($0[column].characters) : nil }
                return isNumeric(cells) ? .trailing : .leading
            }
        }
        return MarkdownTable(alignments: alignments, header: header, rows: rows)
    }

    /// Numbers with a unit of one short word at most, such as "412 Go", "1 200 €" or "−3,5 %". A dash stands for nothing.
    private static func isNumeric(_ cells: [String]) -> Bool {
        let filled = cells.filter { !["", "-", "–", "—"].contains($0) }
        return !filled.isEmpty && filled.allSatisfy {
            $0.wholeMatch(of: number) != nil
        }
    }

    // A literal is compiled again each time that it is reached: kept here, once is enough. They are never written to.
    private nonisolated(unsafe) static let number =
        /[~≈<>+\-−]?\s?[$€£]?\d[\d\s.,:\u{00A0}\u{202F}]*[\s\u{00A0}\u{202F}]?[\p{L}%€$£°µ\/]{0,6}/
    private nonisolated(unsafe) static let breakTag = /<br\s*\/?>/
    private nonisolated(unsafe) static let address = /https?:\/\/[^\s<>"«»]*[^\s<>"«».,;:!?)\]'’]/

    // MARK: Inside a line

    private static func text(_ container: any InlineContainer) -> AttributedString {
        var result = AttributedString()
        for child in container.inlineChildren { append(child, to: &result, style: AttributeContainer()) }
        return result
    }

    private static func append(_ markup: any Markup, to result: inout AttributedString, style: AttributeContainer) {
        switch markup {
        case let text as Markdown.Text:
            appendLinking(text.string, to: &result, style: style)
        case let code as InlineCode:
            result += AttributedString(code.code, attributes: style.adding(.code))
        case is SoftBreak, is LineBreak:
            // The agents do not wrap their lines: a line break is one that they wanted.
            result += AttributedString("\n", attributes: style)
        case let html as InlineHTML:
            let isBreak = html.rawHTML.wholeMatch(of: breakTag) != nil
            result += AttributedString(isBreak ? "\n" : html.rawHTML, attributes: style)
        case let image as Image:
            var style = style
            style.link = image.source.flatMap { URL(string: $0) }
            result += AttributedString(image.plainText, attributes: style)
        default:
            var style = style
            switch markup {
            case is Strong: style = style.adding(.stronglyEmphasized)
            case is Emphasis: style = style.adding(.emphasized)
            case is Strikethrough: style = style.adding(.strikethrough)
            case let link as Markdown.Link: style.link = link.destination.flatMap { URL(string: $0) } ?? .pending
            default: break
            }
            for child in markup.children { append(child, to: &result, style: style) }
        }
    }

    /// cmark leaves bare addresses alone, and agents write many.
    private static func appendLinking(_ string: String, to result: inout AttributedString, style: AttributeContainer) {
        guard style.link == nil, string.contains("://") else {
            result += AttributedString(string, attributes: style)
            return
        }
        var rest = string[...]
        while let match = rest.firstMatch(of: address) {
            result += AttributedString(String(rest[..<match.range.lowerBound]), attributes: style)
            var linked = style
            linked.link = URL(string: String(match.output))
            result += AttributedString(String(match.output), attributes: linked)
            rest = rest[match.range.upperBound...]
        }
        result += AttributedString(String(rest), attributes: style)
    }
}

extension URL {
    /// The address of a link that is still being written.
    public static let pending = URL(string: "suba:pending")!
}

extension AttributeContainer {
    fileprivate func adding(_ intent: InlinePresentationIntent) -> AttributeContainer {
        var copy = self
        copy.inlinePresentationIntent = (copy.inlinePresentationIntent ?? []).union(intent)
        return copy
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: Character) -> String {
        var end = endIndex
        while end > startIndex, self[index(before: end)] == suffix { end = index(before: end) }
        return String(self[..<end])
    }
}
