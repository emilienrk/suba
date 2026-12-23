import Foundation
import Testing
@testable import SubaCore

@Suite struct ObjectsTests {
    private func decode<Value: Decodable>(_ json: String) throws -> Value { try Wire.decode(from: Data(json.utf8)) }
    private func json(_ value: some Encodable) throws -> String { String(decoding: try Wire.encode(value), as: UTF8.self) }

    @Test func anAnswerFromANewerServer() throws {
        let message: Message = try decode("""
            {"id": "a", "rev": 4, "conversation": "c", "position": 2, "role": "agent", "kind": "dream", "status": "paused",
             "text": "Oui", "created_at": 1766412345.25, "files": [], "backend": "claude", "model": null, "started_at": 1766412300,
             "ended_at": 1766412342.5, "actions": 6, "failure": "sleepy", "error": "", "notice": "", "retry_at": null, "mood": 3,
             "blocks": [{"id": "b", "type": "map", "data": {"at": [1, 2]}, "state": {}, "open": true, "text": "Une carte"}]}
            """)
        #expect(message.kind == .unknown && message.status == .unknown && message.failure == .unknown)
        #expect(message.duration == 42.5 && message.createdAt.timeIntervalSince1970 == 1766412345.25)
        #expect(message.blocks[0].content == .unknown && message.blocks[0].text == "Une carte")
    }

    @Test func blocks() throws {
        func block(_ type: String, _ data: String, state: String = "{}") throws -> Block {
            try decode("{\"id\": \"b\", \"type\": \"\(type)\", \"data\": \(data), \"state\": \(state), \"open\": true, \"text\": \"\"}")
        }
        let list = try block("checklist", #"{"title": "Avant", "items": ["a", "b"]}"#, state: #"{"done": [1]}"#)
        #expect(list.content == .checklist(.init(title: "Avant", items: ["a", "b"])) && list.answer == .done([1]))
        let form = try block("form", """
            {"title": "", "submit": "", "fields": [{"id": "maxHeart_rate", "label": "FC", "type": "long_text", "options": [],
             "required": false, "value": null}]}
            """, state: #"{"values": {"maxHeart_rate": "180"}}"#)
        guard case .form(let content) = form.content else { return #expect(Bool(false)) }
        #expect(content.fields[0].id == "maxHeart_rate" && content.fields[0].type == .longText)
        #expect(form.answer == .values(["maxHeart_rate": "180"]))
        let chart = try block("chart", #"{"kind": "bar", "x": ["a", "b"], "series": [{"name": "n", "values": [1.5, null]}], "title": "", "unit": "Go"}"#)
        guard case .chart(let bars) = chart.content else { return #expect(Bool(false)) }
        #expect(bars.series[0].values == [1.5, nil] && bars.kind == .bar)
        let phone = try block("phone", #"{"action": "add_reminder", "title": "t", "notes": "", "list": "", "start": "", "end": "", "place": ""}"#,
                              state: #"{"refused": true}"#)
        guard case .phone(let request) = phone.content else { return #expect(Bool(false)) }
        #expect(request.action == .addReminder && phone.answer == .refused)
        #expect(try block("question", #"{"question": "Quand ?", "options": []}"#, state: #"{"text": "Demain"}"#).answer == .text("Demain"))
        #expect(try block("checklist", #"{"items": 3}"#).content == .unknown)
    }

    /// The server wants whole numbers, and refuses `1.0`.
    @Test func answersToBlocks() throws {
        #expect(try json(BlockAnswer.option(1).body) == #"{"option":1}"#)
        #expect(try json(BlockAnswer.done([0, 2]).body) == #"{"done":[0,2]}"#)
        #expect(try json(BlockAnswer.values(["maxHeart_rate": 180, "ok": true]).body) == #"{"values":{"maxHeart_rate":180,"ok":true}}"#)
        #expect(BlockAnswer.secret("hunter2").state == ["saved": true])
    }

    @Test func onlyWhatChangedIsSent() throws {
        #expect(try json(ConversationChanges(pinned: true)) == #"{"pinned":true}"#)
        #expect(try json(ConversationChanges(title: "  Un \n titre ", model: .some(nil))) == #"{"model":null,"title":"Un titre"}"#)
        #expect(try decode(#"{"model": null, "effort": "low"}"#) == ConversationChanges(model: .some(nil), effort: "low"))
        var agent = AgentChanges()
        (agent.folder, agent.mcpServers, agent.effort) = (.some(nil), ["a"], "high")
        #expect(try json(agent) == #"{"effort":"high","folder":null,"mcp_servers":["a"]}"#)
        #expect(try json(OutgoingMessage(id: "m", text: "Salut")) == #"{"id":"m","text":"Salut"}"#)
    }

    @Test func pairingLinks() throws {
        let link = try #require(URL(string: "suba://pair#eyJ1cmwiOiJodHRwczovL2EuYi9-fj8_IiwiY29kZSI6IngiLCJoZWFkZXJzIjp7IkgiOiIxIn19"))
        #expect(PairingLink(link)?.code == "x" && PairingLink(link)?.headers == ["H": "1"])
        for other in ["suba://pair", "suba://pair#!!", "https://pair#e30", "suba://conversation/1"] {
            #expect(PairingLink(URL(string: other)!) == nil)
        }
    }
}
