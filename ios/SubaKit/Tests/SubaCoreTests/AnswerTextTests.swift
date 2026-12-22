import SubaSamples
import Testing
@testable import SubaCore

@MainActor @Suite struct AnswerTextTests {
    @Test(arguments: Samples.answers.map(\.name), [true, false])
    func endsWhole(name: String, animated: Bool) {
        let text = Samples.answer(name), answer = AnswerText()
        var rest = text[...]
        while !rest.isEmpty {
            answer.receive(String(rest.prefix(23)))
            rest = rest.dropFirst(23)
            for _ in 0..<3 { answer.advance(1 / 60, animated: animated) }
        }
        answer.finish()
        for _ in 0..<40 { answer.advance(1 / 60, animated: animated) }
        #expect(!answer.isWriting && answer.fading == 0)
        #expect(answer.blocks.map(\.content) == MarkdownParser.blocks(text))
    }

    @Test func writtenBeforeIsShownAtOnce() {
        let answer = AnswerText(writing: "Un **mot**, puis")
        #expect(answer.blocks.count == 1 && !answer.advance(1 / 60))
        answer.receive(" un autre")
        #expect(answer.advance(0.1))
    }

    @Test func settledBlocksStayTheSame() {
        let answer = AnswerText(writing: "Un\n\nDeux")
        let first = answer.blocks[0]
        answer.receive(" et trois\n\nQuatre")
        for _ in 0..<60 { answer.advance(1 / 60) }
        #expect(answer.blocks.count == 3 && answer.blocks[0] === first)
    }
}
