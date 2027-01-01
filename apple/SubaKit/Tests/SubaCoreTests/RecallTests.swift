import SubaCore
import Testing

@Suite struct RecallTests {
    let sent = ["three", "two", "three", "", "one"]

    @Test func goesBackThenForward() {
        var recall = Recall()
        #expect(recall.older(than: "", in: sent) == "three")
        #expect(recall.older(than: "three", in: sent) == "two")
        #expect(recall.older(than: "two", in: sent) == "one")
        #expect(recall.older(than: "one", in: sent) == nil)
        #expect(recall.newer(than: "one", in: sent) == "two")
        #expect(recall.newer(than: "two", in: sent) == "three")
        #expect(recall.newer(than: "three", in: sent) == "")
        #expect(recall.newer(than: "", in: sent) == nil)
    }

    @Test func leavesWhatIsWritten() {
        var recall = Recall()
        #expect(recall.older(than: "a draft", in: sent) == nil)
        #expect(recall.newer(than: "a draft", in: sent) == nil)
        #expect(recall.older(than: "", in: sent) == "three")
        #expect(recall.older(than: "three!", in: sent) == nil)
        #expect(recall.newer(than: "three!", in: sent) == nil)
        #expect(recall.older(than: "", in: []) == nil)
    }

    @Test func theSameWordsTypedAgainAreADraft() {
        var recall = Recall()
        #expect(recall.older(than: "", in: sent) == "three")
        recall.changed(to: "three")  // the field has what was brought back
        #expect(recall.newer(than: "three", in: sent) == "")
        #expect(recall.older(than: "", in: sent) == "three")
        recall.changed(to: "")
        recall.changed(to: "three")
        #expect(recall.newer(than: "three", in: sent) == nil && recall.older(than: "three", in: sent) == nil)
    }

    @Test func aMessageSentMeanwhile() {
        var recall = Recall()
        #expect(recall.older(than: "", in: ["two", "one"]) == "two")
        #expect(recall.older(than: "two", in: ["three", "two", "one"]) == "one")
    }
}
