import SubaSamples
import Testing
@testable import SubaCore

@Suite struct CodeHighlighterTests {
    @Test func colorsWithoutLosingText() async throws {
        let code = "for a in b:  # \"<&>\"\n    print('x', 12)"
        let pieces = try #require(await CodeHighlighter.shared.pieces(code, language: "python"))
        #expect(pieces.map(\.text).joined() == code)
        #expect(pieces.first == CodePiece(kind: .keyword, text: "for"))
        #expect(pieces.contains(CodePiece(kind: .comment, text: "# \"<&>\"")))
        #expect(pieces.contains(CodePiece(kind: .number, text: "12")))
        #expect(await CodeHighlighter.shared.pieces(code, language: "caddyfile") == nil)
    }
}
