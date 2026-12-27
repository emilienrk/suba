import Foundation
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
        #expect(!answer.isWriting && answer.tail == .init())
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

    @Test func followsTheWholeText() {
        let text = AnswerText()
        text.follow("Je regarde l’é")
        while text.isBehind { text.advance(1 / 60) }
        text.follow("Je regarde l’état 🏋️ du disque.")
        while text.isBehind { text.advance(1 / 60) }
        #expect(text.blocks.map(\.content) == MarkdownParser.blocks("Je regarde l’état 🏋️ du disque."))
        text.follow("# Le disque est plein\n\nVoilà.")
        text.finish()
        while text.isWriting { text.advance(1 / 60) }
        #expect(text.blocks.map(\.content) == MarkdownParser.blocks("# Le disque est plein\n\nVoilà."))
    }

    /// What was read does not come a second time because the whole answer has a space less than what was written.
    @Test func endsWithoutComingAgain() {
        let text = AnswerText(writing: "Voilà.\n\nC’est fait. ")
        let first = text.blocks[0]
        #expect(text.finish("Voilà.\n\nC’est fait.", MarkdownParser.blocks("Voilà.\n\nC’est fait.")))
        while text.isWriting { text.advance(1 / 60) }
        #expect(text.blocks.count == 2 && text.blocks[0] === first)
        #expect(!AnswerText(writing: " Voilà.").finish("Voilà.", []))
    }

    /// A word has its place before it is seen, all of it, and what was seen never hides again.
    @Test func wordsAreLaidOutBeforeTheyAreSeen() {
        let source = "C’est la **principale** justification de la guerre. Avant les frappes de `juin 2025`, l’Iran avait accumulé de l’uranium enrichi."
        let text = AnswerText()
        text.follow(source)
        text.finish()
        var seen = 0, laidOut = ""
        while text.isWriting {
            text.advance(1 / 120)
            guard text.isWriting, case .paragraph(let all)? = text.blocks.last?.content else { continue }
            let words = String(all.characters), shown = words.count - text.tail.hidden
            #expect(shown >= seen && words.hasPrefix(laidOut.trimmingCharacters(in: ["*", "`"])))
            if shown < words.count {
                let next = words.dropFirst(shown), rest = source.filter { $0 != "*" && $0 != "`" }.dropFirst(shown)
                #expect(next.contains(" ") || next.count > 8 || rest.count == next.count)
            }
            (seen, laidOut) = (shown, words)
        }
        #expect(seen > 100 && text.tail == .init())
    }

    /// Below the screen, by pieces: it ends the same, and says each block that changed.
    @Test(arguments: Samples.answers.map(\.name)) func catchesUp(name: String) {
        let source = Samples.answer(name), text = AnswerText()
        text.follow(source)
        text.finish(MarkdownParser.blocks(source))
        var known: [MarkdownBlock] = []
        while text.isWriting {
            text.catchUp(90)
            for index in text.takeChanged().sorted() where index < text.blocks.count {
                if index == known.count { known.append(text.blocks[index].content) } else { known[index] = text.blocks[index].content }
            }
        }
        #expect(text.blocks.map(\.content) == MarkdownParser.blocks(source))
        #expect(Array(known.prefix(text.blocks.count)) == MarkdownParser.blocks(source))
    }

    /// What was said before an action goes to the steps, even when the screen had not shown it yet.
    @Test func leavesNothingBehind() {
        let text = AnswerText()
        #expect(text.isEmpty)
        text.follow("Je regarde.\n\nPuis je répare.")
        #expect(!text.isEmpty && text.blocks.isEmpty)
        while text.isBehind { text.advance(1 / 60) }
        _ = text.takeChanged()
        text.follow("")
        #expect(text.isEmpty && !text.isBehind && text.takeChanged() == [0, 1])
    }
}
