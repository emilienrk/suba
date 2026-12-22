import Foundation

/// An answer as it is read aloud on the iPhone: the words, without the signs of Markdown. The code is left out, as on the server.
public enum SpokenText {
    /// One for each breath.
    public static func passages(_ markdown: String) -> [String] {
        passages(MarkdownParser.blocks(markdown))
    }

    private static func passages(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.flatMap(passages).map(\.trimmed).filter { !$0.isEmpty }
    }

    private static func passages(_ block: MarkdownBlock) -> [String] {
        switch block {
        case .paragraph(let text), .heading(_, let text): [words(text)]
        case .quote(let blocks): passages(blocks)
        case .image(_, let alt): [alt]
        case .table(let table): table.rows.map { row(table.header.map(words), $0.map(words)) }
        case .list(let list):
            list.items.enumerated().flatMap { index, item in
                var said = passages(item.blocks)
                if let start = list.start, let first = said.first { said[0] = "\(start + index). \(first)" }
                return said
            }
        case .code, .rule: []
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
    private static func words(_ text: AttributedString) -> String {
        text.runs.map { run in
            let said = String(text[run.range].characters)
            guard let link = run.link, said.contains("://") else { return said }
            return link.host() ?? ""
        }
        .joined()
    }
}
