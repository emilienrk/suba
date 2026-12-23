import Foundation
import Testing
@testable import SubaCore

@Suite struct EventParserTests {
    private func events(_ text: String) -> [StreamEvent] {
        var parser = EventParser()
        return text.utf8.compactMap { parser.add($0) }
    }

    private func event(_ name: String, _ data: String, id: Int? = nil) -> StreamEvent {
        StreamEvent(name: name, data: Data(data.utf8), id: id)
    }

    @Test func eachForm() {
        #expect(events(": ping\n\n") == [])
        #expect(events("id: 12\nevent: change\ndata: {\"a\":1}\n\n") == [event("change", "{\"a\":1}", id: 12)])
        #expect(events("event: live\ndata: {}\n\nevent: reset\ndata: {}\n\n") == [event("live", "{}"), event("reset", "{}")])
        #expect(events("data: one\ndata: two\n\n") == [event("message", "one\ntwo")])
        #expect(events("event: change\ndata:no space\n\n") == [event("change", "no space")])
        #expect(events("data: a: b\n\n") == [event("message", "a: b")])
    }

    /// The id of an event is not that of the next one.
    @Test func nothingIsLeftFromTheLastEvent() {
        #expect(events("id: 3\nevent: change\ndata: x\n\ndata: y\n\n") == [event("change", "x", id: 3), event("message", "y")])
    }

    @Test func otherEndsOfLine() {
        #expect(events("event: live\r\ndata: x\r\n\r\n: ping\r\n\r\ndata: y\r\r") == [event("live", "x"), event("message", "y")])
    }

    @Test func anEventThatIsCutIsNotGiven() {
        #expect(events("id: 4\nevent: change\ndata: {}\n") == [])
        #expect(events("id: 4\nevent: change\n\n") == [])
    }

    @Test func accentsAndEmojis() {
        #expect(events("data: \u{2028}é🏋️\n\n") == [event("message", "\u{2028}é🏋️")])
    }
}
