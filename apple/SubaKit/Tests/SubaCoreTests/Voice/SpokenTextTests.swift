import SubaSamples
import Testing
@testable import SubaCore

@Suite struct SpokenTextTests {
    @Test func withoutTheSigns() {
        #expect(SpokenText.passages("""
        ## Le **disque** est plein

        Lance `df -h`, puis lis [la doc](https://example.com/a?b=1) ou https://restic.net/x/y.

        1. Trier
        2. *Relancer*

        - [x] Fait
        - Reste
          - Un détail

        > Une ~~vieille~~ note

        ```sh
        rm -rf /
        ```

        ---
        """) == [
            "Le disque est plein", "Lance df -h, puis lis la doc ou restic.net.", "1. Trier", "2. Relancer", "Fait", "Reste",
            "Un détail", "Une vieille note",
        ])
    }

    @Test func aTableIsReadByRow() {
        #expect(SpokenText.passages("| Dossier | Avant |\n|---|---|\n| Photos | 412 Go |\n| Bases | |") ==
            ["Dossier : Photos, Avant : 412 Go", "Dossier : Bases"])
    }

    @Test func onlyCodeSaysNothing() {
        #expect(SpokenText.passages("```\nls\n```").isEmpty && SpokenText.passages("").isEmpty)
    }

    @Test(arguments: Samples.answers.map(\.name))
    func aRealAnswer(name: String) {
        let passages = SpokenText.passages(Samples.answer(name))
        #expect(!passages.isEmpty)
        #expect(passages.allSatisfy { !$0.contains("**") && !$0.contains("](") && !$0.contains("```") && !$0.contains("://") })
    }
}
