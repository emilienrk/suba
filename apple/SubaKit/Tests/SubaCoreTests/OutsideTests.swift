import Foundation
import GRDB
import SubaTesting
import Testing
@testable import SubaCore

/// What the notifications and the Live Activities say, and what is done from them.
@Suite struct NoticeTests {
    /// As `push.py` sent them to a trial server's Apple.
    private static let question = #"""
        {"aps": {"badge": 0, "thread-id": "velos", "mutable-content": 1, "interruption-level": "active", "sound": "default", "alert":
        {"title": "Veille", "subtitle": "Compare les vélos", "body": "Je relance quand ?"}, "category": "QUESTION"}, "type": "question",
        "conversation": "velos", "message": "a1", "block": "b1", "options": ["Maintenant", "Cette nuit"], "agent": "veille"}
        """#
    private static let phone = #"""
        {"aps": {"category": "PHONE"}, "type": "phone", "conversation": "c", "message": "a1", "block": "b1", "options": [], "phone":
        {"action": "add_reminder", "title": "Acheter du café", "start": "2026-12-24T18:00"}, "agent": "assistant"}
        """#

    private func notice(_ text: String) throws -> Notice {
        let payload = try JSONSerialization.object(Data(text.utf8)), aps = payload["aps"] as! JSONObject
        return try #require(Notice(category: aps["category"] as! String, payload))
    }

    @Test func whatItSays() throws {
        let question = try notice(Self.question)
        #expect(question.category == .question && question.conversation == "velos" && question.message == "a1" && question.block == "b1")
        #expect(question.options == ["Maintenant", "Cette nuit"] && question.agent == "veille" && question.phone == nil)
        let phone = try #require(try notice(Self.phone).phone)
        #expect(phone.action == .addReminder && phone.title == "Acheter du café" && phone.list == "")
        #expect(try Notice(category: "PHONE", notice(Self.phone).info) == notice(Self.phone))
        #expect(Notice(category: "QUESTION", question.info) == question)
        #expect(Notice(category: "QUESTION", ["conversation": "velos"]) == nil)
        #expect(Notice(category: "APPROVAL", question.info)?.category == .approval)
        for button in [Notice.Button.reply, .read, .retry, .accept, .refuse, .open, .option(0), .option(7)] {
            #expect(Notice.Button(id: button.id) == button)
        }
        #expect(Notice.Button(id: "com.apple.UNNotificationDefaultActionIdentifier") == nil)
    }

    @Test func whichAppleItIsSignedFor() {
        func profile(_ environment: String) -> Data {
            Data([0x30, 0x80, 0xff]) + Data("""
                <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Name</key><string>x</string>
                <key>Entitlements</key><dict><key>aps-environment</key><string>\(environment)</string></dict></dict></plist>
                """.utf8) + Data([0x00, 0xa0])
        }
        #expect(DeviceChanges.Push.Environment(profile: profile("development")) == .development)
        #expect(DeviceChanges.Push.Environment(profile: profile("production")) == .production)
        #expect(DeviceChanges.Push.Environment(profile: nil) == .production)
        #expect(DeviceChanges.Push.Environment(profile: Data("nothing".utf8)) == .production)
    }

    @Test func theDatesOfAnAgent() throws {
        let calendar = Calendar(identifier: .gregorian)
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 18)))
        for text in ["2026-12-24T18:00", "2026-12-24 18:00:00", "2026-12-24T18:00:00.000"] {
            let read = try #require(Moment(text))
            #expect(read.date == evening && read.hasTime)
        }
        let zone = try #require(Moment("2026-12-24T18:00:00+01:00"))
        #expect(zone.date == Date(timeIntervalSince1970: 1_798_131_600) && zone.hasTime)
        #expect(Moment("2026-12-24T17:00:00Z")?.date == zone.date)
        #expect(Moment("2026-12-24")?.hasTime == false)
        for text in ["demain", "2026-13-01", "2026-02-30", ""] { #expect(Moment(text) == nil) }
    }

    /// The notification announces the end that the card shows and that the calendar will get, even when the agent gave none.
    @Test func theNotificationSaysWhatIsDone() {
        func event(_ start: String, _ end: String = "") -> String {
            Block.PhoneRequest(action: .addEvent, title: "Dentiste", notes: "", list: "Perso", start: start, end: end, place: "").line
        }
        #expect(event("2026-12-24T18:00") == event("2026-12-24T18:00", "2026-12-24T19:00"))
        #expect(event("2026-12-24").filter { $0 == "–" }.isEmpty && event("demain").hasPrefix("demain"))
    }
}

@Suite struct AnswerStateTests {
    /// iOS decodes it with a decoder of its own, without our settings.
    @Test func whatTheServerSends() throws {
        let sent = #"{"status": "running", "actions": 1, "started_at": 1798131600.5, "message": "a1", "hidden": false, "said": "Je regarde.", "question": {"block": "b1", "text": "On continue ?", "options": ["Oui", "Non", "Peut-être"]}}"#
        let state = try JSONDecoder().decode(AnswerState.self, from: Data(sent.utf8))
        #expect(state.status == .running && state.actions == 1 && state.start == Date(timeIntervalSince1970: 1_798_131_600.5))
        #expect(state.question?.options == ["Oui", "Non", "Peut-être"] && state.isStopping == nil && state.said == "Je regarde.")
        let hidden = #"{"status": "newer", "actions": 0, "started_at": null, "message": "a1", "hidden": true, "question": {"block": "b1"}}"#
        let secret = try JSONDecoder().decode(AnswerState.self, from: Data(hidden.utf8))
        #expect(secret.status == .unknown && secret.start == nil && secret.question?.block == "b1" && secret.question?.text == nil)
    }

    /// What the app shows by itself is what the server would have sent.
    @Test func whatTheAppMakesOfIt() throws {
        var answer = Message(id: "a1", position: 2, role: .agent, status: .running, text: "")
        answer.startedAt = Date(timeIntervalSince1970: 100)
        answer.blocks = [Block(id: "b1", type: "question", data: ["question": "Oui ?", "options": ["a", "b", "c", "d"]], state: [:], open: true, text: "")]
        let shown = AnswerState(answer, actions: 3, hidden: false)
        #expect(shown.question == .init(block: "b1", text: "Oui ?", options: ["a", "b", "c"]) && shown.actions == 3 && shown.startedAt == 100)
        #expect(AnswerState(answer, actions: 3, hidden: true).question == .init(block: "b1"))
        #expect(AnswerState(answer, actions: 3, said: "Je regarde.", hidden: false).said == nil)  // the question takes its place
        answer.blocks = []
        #expect(AnswerState(answer, actions: 3, said: "Je regarde.", hidden: false).said == "Je regarde.")
        #expect(AnswerState(answer, actions: 3, said: "Je regarde.", hidden: true).said == nil)
        answer.status = .stopped
        #expect(AnswerState(answer, actions: 3, said: "Je regarde.", hidden: false).said == "Je regarde.")
        (answer.status, answer.actions) = (.done, 5)
        #expect(AnswerState(answer, actions: 3, hidden: false).question == nil && AnswerState(answer, actions: 3, hidden: false).actions == 5)
    }
}

@Suite struct OutsideStoreTests {
    private func store(_ conversations: [JSONObject]) async throws -> Store {
        let store = try Store()
        try await store.restart(from: Wrote.everything(conversations))
        for conversation in conversations { try await store.add([], to: conversation["id"] as! String) }
        return store
    }

    private func notice(_ message: String, block: String? = nil, rev: Int? = nil, at position: Int? = 2) -> Notice {
        Notice(category: "ANSWER", ["conversation": "c", "message": message, "block": block as Any, "rev": rev as Any, "position": position as Any])!
    }

    @Test func theWorkOfAConversation() async throws {
        let store = try await store([Wrote.conversation("c")])
        #expect(try !store.turn("c").isAtWork && store.turn("c").known == nil)
        try store.send(OutgoingMessage(id: "u1", text: "bonjour"), to: "c")
        #expect(try store.turn("c").isAtWork && store.turn("c").known == nil)  // the server does not have it
        try await store.apply(["messages": [Wrote.message("u1", 1, rev: 2, ["status": "queued"])]], 2)
        #expect(try store.turn("c").known == "u1")
        try await store.apply(["messages": [Wrote.message("u1", 1, rev: 3), Wrote.message("a1", 2, rev: 3, ["status": "running"])]], 3)
        #expect(try store.turn("c").known == "a1" && store.turn("c").waiting == nil)
        try await store.apply(["messages": [Wrote.message("u2", 3, rev: 4, ["status": "queued"]), Wrote.message("a1", 2, rev: 4)]], 4)
        #expect(try store.turn("c").isAtWork && store.turn("c").known == "u2" && store.turn("c").answer?.id == "a1")
        try await store.apply(["messages": [Wrote.message("u2", 3, rev: 5, ["status": "stopped"])]], 5)
        #expect(try !store.turn("c").isAtWork)
        try await store.apply(["deleted": [["kind": "conversation", "id": "c"]]], 6)
        #expect(try store.turn("c") == Turn(conversation: nil, last: [], leaving: nil))
    }

    /// An incognito conversation is only in memory.
    @MainActor @Test func theWorkOfAnIncognitoOne() throws {
        let live = Live()
        func apply(_ messages: [JSONObject]) throws {
            live.apply(try Wire.decode(Live.IncognitoChange.self, from: Wrote.data(["conversations": [Wrote.conversation("i")], "messages": messages])))
        }
        try apply([Wrote.message("u1", 1, in: "i", ["status": "queued"])])
        #expect(Turn(live.rooms["i"]!).known == "u1")
        try apply([Wrote.message("u1", 1, in: "i"), Wrote.message("a1", 2, in: "i", ["status": "running"])])
        #expect(Turn(live.rooms["i"]!).known == "a1" && Turn(live.rooms["i"]!).isAtWork)
        try apply([Wrote.message("a1", 2, in: "i")])
        #expect(!Turn(live.rooms["i"]!).isAtWork)
    }

    @Test func theBadge() async throws {
        let store = try await store([Wrote.conversation("a", ["unread": 2]), Wrote.conversation("b", ["unread": 1]), Wrote.conversation("c"),
                                     Wrote.conversation("old", ["unread": 1, "archived": true])])
        #expect(try store.unread() == 2)
        try store.markRead("a", through: 9)
        #expect(try store.unread() == 1)
        try await store.apply(["conversations": [Wrote.conversation("hook", rev: 2, ["unread": 1, "origin": "webhook:ci"])]], 2)
        var all = store.followingUnread().makeAsyncIterator(), automatic = store.followingUnread(isAutomatic: true).makeAsyncIterator()
        #expect(try await all.next() == 2)
        #expect(try await automatic.next() == 1)
    }

    /// Like the server: three mornings that nobody read are one thing to read.
    @Test func aTaskCountsForOneInTheBadge() async throws {
        let store = try await store([
            Wrote.conversation("mine", ["unread": 1]), Wrote.conversation("mon", ["task": "t", "unread": 1]),
            Wrote.conversation("tue", ["task": "t", "unread": 2]), Wrote.conversation("other", ["task": "u", "unread": 1]),
        ])
        #expect(try store.unread() == 3)
    }

    @Test func whatANotificationStillHasToSay() async throws {
        let store = try await store([Wrote.conversation("c")])
        func question(_ open: Bool) -> JSONObject {
            ["status": "running", "blocks": [["id": "b", "type": "question", "data": [:], "state": [:], "open": open, "text": ""]]]
        }
        try await store.add([Wrote.message("a1", 2), Wrote.message("a2", 4, question(true))])
        let notices = [notice("a1"), notice("a2", block: "b"), notice("not here yet")]
        #expect(try store.settled(among: notices) == [])
        try store.markRead("c", through: 4)
        #expect(try store.settled(among: notices) == [notices[0]])  // the question still waits for its answer
        try await store.apply(["messages": [Wrote.message("a2", 4, rev: 2, question(false))]], 2)
        #expect(try store.settled(among: notices) == Array(notices.prefix(2)))
        try await store.apply(["messages": [Wrote.message("a3", 6, rev: 3)]], 3)
        #expect(try store.settled(among: [notice("a3")]) == [])
        try store.change(["c"], ConversationChanges(archived: true))  // the badge does not count it any more either
        #expect(try store.settled(among: [notice("a3")]) == [notice("a3")])
    }

    /// A message that is not here was deleted, or has not come yet: the revision tells.
    @Test func theNotificationOfWhatWasDeleted() async throws {
        let store = try await store([Wrote.conversation("c")]), notices = [notice("a1", rev: 3), notice("a1", block: "b", rev: 3)]
        #expect(try store.settled(among: notices) == [] && !store.knows(3))
        try await store.apply(["conversations": [Wrote.conversation("c", rev: 3)], "messages": [Wrote.message("u1", 1, rev: 3), Wrote.message("a1", 2, rev: 3, ["status": "running"])]], 3)
        #expect(try store.settled(among: [notice("a1", rev: 3)]) == [] && store.knows(3))
        try await store.apply(["deleted": [["kind": "message", "id": "a1"]], "messages": [Wrote.message("a2", 4, rev: 4)]], 4)
        #expect(try store.settled(among: notices) == notices)
        try await store.apply(["deleted": [["kind": "conversation", "id": "c"]]], 5)
        #expect(try store.settled(among: notices) == notices)
        // One that has not come yet, and those of an older server or of an incognito conversation, which nothing tells apart.
        #expect(try store.settled(among: [notice("a1", rev: 6), notice("a1")]) == [])
    }

    /// An answer that failed, was read, and ran again on another device: this copy still has the former one.
    @Test func theNotificationOfAnAnswerThatRanAgain() async throws {
        let store = try await store([Wrote.conversation("c", ["read_through": 2])])
        try await store.apply(["messages": [Wrote.message("a1", 2, rev: 2, ["status": "failed"])]], 2)
        #expect(try store.settled(among: [notice("a1", rev: 2)]) == [notice("a1", rev: 2)])
        #expect(try store.settled(among: [notice("a1", rev: 5, at: 4)]) == [])
    }

    /// The messages here only begin after it: nothing says that it was deleted.
    @Test func theNotificationOfWhatIsFurtherUp() async throws {
        let store = try await store([Wrote.conversation("c")])
        try await store.apply(["messages": [Wrote.message("u9", 50, rev: 4), Wrote.message("a9", 51, rev: 4)]], 4)
        #expect(try store.settled(among: [notice("old", rev: 3), notice("gone", rev: 3, at: 60)]) == [notice("gone", rev: 3, at: 60)])
    }

    @Test func whatIsAskedOfTheIPhone() async throws {
        let store = try await store([Wrote.conversation("c")])
        func asking(_ type: String, open: Bool = true) -> JSONObject {
            let request = ["action": "list_events", "title": "", "notes": "", "list": "", "start": "2026-12-22", "end": "", "place": ""]
            return ["status": "done", "blocks": [["id": "\(type)-\(open)", "type": type, "data": request, "state": [:], "open": open, "text": ""]]]
        }
        try await store.add([Wrote.message("a1", 2, asking("phone", open: false)), Wrote.message("a2", 4, asking("phone")),
                             Wrote.message("a3", 6, asking("another")),
                             Wrote.message("a4", 8, asking("phone").merging(["source": "a2"]) { $1 })])
        var requests = store.phoneRequests().makeAsyncIterator()
        let asked = try #require(try await requests.next())
        #expect(asked.map(\.id) == ["phone-true"] && asked[0].message == "a2" && asked[0].conversation == "c" && asked[0].request.isReading)
        // Answered, even if the server does not know it yet.
        try store.answer("phone-true", in: "c", .result([:]))
        #expect(try await requests.next() == [])
    }
}
