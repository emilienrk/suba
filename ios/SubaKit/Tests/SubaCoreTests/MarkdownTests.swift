import Foundation
import SubaSamples
import Testing
@testable import SubaCore

private func plain(_ blocks: [MarkdownBlock]) -> [String] {
    blocks.flatMap { block -> [String] in
        switch block {
        case .paragraph(let text), .heading(_, let text): [String(text.characters)]
        case .list(let list): list.items.flatMap { plain($0.blocks) }
        case .quote(let blocks): plain(blocks)
        case .code(_, let text): [text]
        case .table(let table): ([table.header] + table.rows).map { $0.map { String($0.characters) }.joined(separator: "|") }
        case .image(_, let alt): [alt]
        case .rule: ["---"]
        }
    }
}

@Suite struct MarkdownTests {
    @Test func theWordsAlone() {
        let source = "# Titre\n\nUn **mot** et [un lien](https://a.fr).\n\n1. un\n2. deux\n\n- [x] fait\n\n```sh\nls *\n```\n\n|a|b|\n|-|-|\n|1|2|"
        #expect(MarkdownParser.blocks(source).words == "Titre\n\nUn mot et un lien.\n\n1. un\n2. deux\n\n☑ fait\n\nls *\n\na\tb\n1\t2")
    }

    @Test(arguments: Samples.answers.map(\.name))
    func writtenLiveEndsLikeTheWhole(name: String) {
        let text = Samples.answer(name)
        var live = LiveMarkdown()
        for character in text { live.append(String(character)) }
        #expect(live.blocks == MarkdownParser.blocks(text))
    }

    /// Nothing that was shown may change or disappear: that is what makes lines jump.
    @Test(arguments: Samples.answers.map(\.name))
    func whatIsShownStays(name: String) {
        var live = LiveMarkdown()
        var written = "", shown = ""
        for character in Samples.answer(name) {
            live.append(String(character))
            written.append(character)
            let now = plain(live.blocks).joined(separator: "\n")
            #expect(now.hasPrefix(shown), "after “\(written.suffix(30))”: “\(shown.suffix(30))” became “\(now.suffix(30))”")
            shown = now
        }
    }

    @Test(arguments: [
        ("Le **disque", "Le **disque**"), ("Le **disque*", "Le **disque**"), ("Le **", "Le "), ("Le *mot ", "Le *mot*"),
        ("Un `cod", "Un `cod`"), ("Un `", "Un "), ("***tout", "***tout***"), ("~~non", "~~non~~"),
        ("snake_case", "snake_case"), ("2 * 3", "2 * 3"), ("**a** et *b", "**a** et *b*"),
        ("Voir [la do", "Voir [la do](suba:pending)"), ("Voir [la doc](https://ex", "Voir [la doc](suba:pending)"),
        ("Voir [la doc](https://e.fr) et", "Voir [la doc](https://e.fr) et"), ("**[gras", "**[gras](suba:pending)**"),
        ("Une image ![alt](ht", "Une image "), ("Attention !", "Attention !"),
        ("Un titre ?\n-", "Un titre ?"), ("- fait\n- [", "- fait"), ("## ", ""), ("1", ""), ("| a | b |\n|--", ""),
        ("| a |\n|---|\n| 1 |\n| 2", "| a |\n|---|\n| 1 |"), ("```py", ""), ("```py\nx = 1\n``", "```py\nx = 1"),
        ("```py\nx = \"**a\"", "```py\nx = \"**a\""),
    ])
    func openEndingIsClosed(source: String, closed: String) {
        #expect(OpenEnding.close(source) == closed)
    }

    @Test func columnsOfNumbersAreTrailing() throws {
        func alignments(_ source: String) throws -> [MarkdownTable.Alignment] {
            guard case .table(let table) = try #require(MarkdownParser.blocks(source).first) else { return [] }
            return table.alignments
        }
        #expect(try alignments(Samples.answer("disque-plein").components(separatedBy: "\n\n")[1]) == [.leading, .trailing, .trailing])
        #expect(try alignments("|a|b|c|\n|---|:-:|---|\n|1 200 €|2|3 fois par jour|\n|—|4|5|") == [.trailing, .center, .leading])
    }

    @Test func styles() throws {
        guard case .paragraph(let text) = try #require(MarkdownParser.blocks("Un **mot** et `code`, https://a.fr/b. Fin").first)
        else { return }
        func piece(_ words: String) -> AttributedString.Runs.Run? { text.range(of: words).flatMap { text[$0].runs.first } }
        #expect(piece("mot")?.inlinePresentationIntent == .stronglyEmphasized)
        #expect(piece("code")?.inlinePresentationIntent == .code)
        #expect(piece("https://a.fr/b")?.link == URL(string: "https://a.fr/b"))
        #expect(piece(". Fin")?.link == nil)
    }

    @Test func listsKeepTheirShape() {
        #expect(MarkdownParser.blocks("3. a\n4. b\n   - [x] c\n   - [ ] d") == [
            .list(MarkdownList(start: 3, items: [
                .init(isDone: nil, blocks: [.paragraph("a")]),
                .init(isDone: nil, blocks: [.paragraph("b"), .list(MarkdownList(start: nil, items: [
                    .init(isDone: true, blocks: [.paragraph("c")]), .init(isDone: false, blocks: [.paragraph("d")]),
                ]))]),
            ])),
        ])
    }
}
