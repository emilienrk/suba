import Foundation

/// An answer as it is read aloud on the iPhone: the words, without the signs of Markdown. The code is left out, as on the server.
public enum SpokenText {
    /// One for each breath.
    public static func passages(_ markdown: String) -> [String] {
        passages(MarkdownParser.blocks(markdown), isWhole: false)
    }

    /// In one piece, for another app, which may do something else than read it aloud: the code stays, and the addresses too.
    public static func whole(_ markdown: String) -> String {
        passages(MarkdownParser.blocks(markdown), isWhole: true).joined(separator: "\n")
    }

    private static func passages(_ blocks: [MarkdownBlock], isWhole: Bool) -> [String] {
        blocks.flatMap { passages($0, isWhole) }.map(\.trimmed).filter { !$0.isEmpty }
    }

    private static func passages(_ block: MarkdownBlock, _ isWhole: Bool) -> [String] {
        func words(_ text: AttributedString) -> String { isWhole ? String(text.characters) : said(text) }
        return switch block {
        case .paragraph(let text), .heading(_, let text): [words(text)]
        case .quote(let blocks): passages(blocks, isWhole: isWhole)
        case .image(_, let alt): [alt]
        case .table(let table): table.rows.map { row(table.header.map(words), $0.map(words)) }
        case .list(let list):
            list.items.enumerated().flatMap { index, item in
                var said = passages(item.blocks, isWhole: isWhole)
                if let start = list.start, let first = said.first { said[0] = "\(start + index). \(first)" }
                return said
            }
        case .code(_, let text): isWhole ? [text] : []
        case .rule: []
        }
    }

    /// "Dossier : Photos, Avant : 412 Go."
    private static func row(_ header: [String], _ cells: [String]) -> String {
        cells.enumerated().compactMap { column, cell in
            guard !cell.isEmpty else { return nil }
            let name = column < header.count ? header[column] : ""
            return name.isEmpty ? cell : "\(name) : \(cell)"
        }
        .joined(separator: ", ")
    }

    /// Of a bare address, only the name of the site.
    private static func said(_ text: AttributedString) -> String {
        text.runs.map { run in
            let said = String(text[run.range].characters)
            guard let link = run.link, said.contains("://") else { return said }
            return link.host() ?? ""
        }
        .joined()
    }
}
