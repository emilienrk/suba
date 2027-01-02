import Foundation
import GRDB

/// What waits for the user, for the widget: the answer of `POST /glance`.
public struct Glance: Codable, Equatable, Sendable {
    /// The `kind` of the widget.
    public static let widget = "glance"

    public struct Part<Item: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        public var count: Int
        /// The latest. Without those of the locked conversations, and empty when the content is hidden: these only count.
        public var first: [Item]

        public init(_ first: [Item], count: Int? = nil) { (self.count, self.first) = (count ?? first.count, first) }
    }

    public struct Question: Codable, Hashable, Sendable {
        public enum Kind: String, Word { case question, phone, approval, unknown }

        public var conversation: String
        public var title: String
        public var agent: String
        public var message: String
        public var block: String
        public var type: Kind
        // Only of a question.
        public var text: String?
        public var options: [String]?

        /// The characters that fit on the buttons of a line, whatever the size of the text.
        private static let room = 72

        /// What its buttons say. Empty when it has to be read in the app: an approval, what is asked of the iPhone, or an option
        /// that is too long to be read whole on a button.
        public var choices: [String] {
            guard type == .question, let options, !options.isEmpty else { return [] }
            let choices = options.count > 3 ? Array(options.prefix(2)) : options
            let places = options.count > 3 ? 3 : options.count  // « Autre… » has one
            return choices.allSatisfy { $0.count <= Self.room / places } ? choices : []
        }

        /// The app has more to offer than these buttons.
        public var hasMore: Bool { choices.count < (options?.count ?? 0) || choices.isEmpty }
    }

    public struct Subject: Codable, Hashable, Sendable {
        public var conversation: String
        public var title: String
        public var agent: String
        /// The beginning of the work, or the last thing that came.
        public var at: Date
    }

    public var questions: Part<Question>
    public var work: Part<Subject>
    public var unread: Part<Subject>

    public init(questions: Part<Question> = .init([]), work: Part<Subject> = .init([]), unread: Part<Subject> = .init([])) {
        (self.questions, self.work, self.unread) = (questions, work, unread)
    }

    public var isQuiet: Bool { questions.count + work.count + unread.count == 0 }

    public enum Line: Hashable, Sendable {
        case question(Question), work(Subject), unread(Subject)

        public var conversation: String {
            switch self {
            case .question(let question): question.conversation
            case .work(let subject), .unread(let subject): subject.conversation
            }
        }
    }

    /// The most pressing first. A conversation that waits, or works, does not come back as unread.
    public func lines(_ most: Int) -> [Line] {
        var lines = questions.first.map(Line.question)
        for line in work.first.map(Line.work) + unread.first.map(Line.unread)
        where !lines.contains(where: { $0.conversation == line.conversation }) { lines.append(line) }
        return Array(lines.prefix(most))
    }

    /// What a touch opens when the widget has a single place for it: what is alone to wait, or else the list.
    public var link: URL {
        let only = switch (questions.count, work.count + unread.count) {
        case (1, _): questions.first.first?.conversation
        case (0, 1): lines(1).first?.conversation
        default: String?.none
        }
        return only.map(Self.link) ?? URL(string: "suba://discussions")!
    }

    public static func link(_ conversation: String) -> URL { URL(string: "suba://conversation/\(conversation)")! }
}

extension Glance {
    /// For who looks at the widget before they have it.
    public static func example(_ agent: String) -> Glance {
        Glance(
            questions: .init([Question(
                conversation: "disk", title: String(localized: "Copie des photos", bundle: .module), agent: agent, message: "", block: "",
                type: .question, text: String(localized: "Le disque est presque plein. Je supprime les vieilles copies ?", bundle: .module),
                options: [String(localized: "Oui", bundle: .module), String(localized: "Pas maintenant", bundle: .module)])]),
            work: .init([Subject(conversation: "trip", title: String(localized: "Voyage à Lisbonne", bundle: .module), agent: agent, at: .now - 272)]),
            unread: .init([Subject(conversation: "bills", title: String(localized: "Factures de décembre", bundle: .module), agent: agent, at: .now - 1_500)]))
    }
}

// MARK: Reading it

extension Glance {
    /// What the widget has to show.
    public struct Reading: Equatable, Sendable {
        public enum Problem: Sendable {
            case unpaired
            /// The server does not know of the widget.
            case outdated
            /// `glance` is then what it last said, if it ever did.
            case unreachable
        }

        public var glance: Glance?
        public var at: Date
        public var problem: Problem?

        public init(_ glance: Glance? = nil, at date: Date = .now, problem: Problem? = nil) {
            (self.glance, at, self.problem) = (glance, date, problem)
        }
    }

    /// `api` is null when this iPhone is not paired.
    public static func read(_ api: API?, _ shared: SharedFolder?, push: DeviceChanges.Push?) async -> Reading {
        guard let api else {
            shared?.forgetGlance()
            return Reading(problem: .unpaired)
        }
        do {
            let glance = try await api.glance(push: push)
            shared?.keep(.init(glance: glance, at: .now, device: api.pairing.device))
            return Reading(glance)
        } catch let error as APIError where error.code == .unknownDevice {
            shared?.forgetGlance()
            return Reading(problem: .unpaired)
        } catch let error as APIError where error.code == .notFound {
            return Reading(problem: .outdated)
        } catch {
            let kept = shared?.glance().flatMap { $0.device == api.pairing.device ? $0 : nil }
            return Reading(kept?.glance, at: kept?.at ?? .now, problem: .unreachable)
        }
    }
}

extension SharedFolder {
    struct KeptGlance: Codable {
        var glance: Glance
        var at: Date
        /// The one that it was given to: another pairing may be with another server.
        var device: String
    }

    private var glanceFile: URL { url.appending(path: "glance.json") }

    func glance() -> KeptGlance? {
        (try? Data(contentsOf: glanceFile)).flatMap { try? JSONDecoder().decode(KeptGlance.self, from: $0) }
    }

    func keep(_ glance: KeptGlance) {
        try? JSONEncoder().encode(glance).write(to: glanceFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func forgetGlance() {
        try? FileManager.default.removeItem(at: glanceFile)
    }
}

// MARK: What the app knows better

extension Client {
    /// Takes what is not true any more away from what the widget last had, and may have to show again without a connection. True when
    /// there was something: the widget has to be drawn again.
    public func tidyGlance() -> Bool {
        guard let shared, var kept = shared.glance(),
              let glance = try? store.tidied(kept.glance, for: api.pairing.device, knowsAll: isConnected), glance != kept.glance else { return false }
        kept.glance = glance
        shared.keep(kept)
        return true
    }
}

extension Store {
    private enum Fate { case shown, hidden, over }

    /// Without what was answered, read or put away here, even if the server does not know yet, nor the words of what is hidden.
    /// `knowsAll`: a conversation that is not here was deleted.
    func tidied(_ glance: Glance, for device: String, knowsAll: Bool) throws -> Glance {
        let notices = glance.questions.first.compactMap { Notice(category: "", ["conversation": $0.conversation, "message": $0.message, "block": $0.block]) }
        let closed = try Set(settled(among: notices).compactMap(\.block))
        return try database.read { db in
            let hides = try Bool.fetchOne(db, sql: "SELECT json ->> '$.notify.hide' FROM devices WHERE id = ?", arguments: [device]) ?? false
            let answered = try Set(String.fetchAll(db, sql: "SELECT id FROM outbox WHERE kind = 'block'"))
            func fate(_ conversation: String, isUnread: Bool = false) throws -> Fate {
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT c.archived, c.locked OR coalesce(h.locked, 0) AS locked, coalesce(c.edited, c.json) ->> '$.unread' AS unread
                    FROM conversations c LEFT JOIN conversations h ON h.id = c.chief WHERE c.id = ?
                    """, arguments: [conversation]) else { return knowsAll ? .over : hides ? .hidden : .shown }
                return row["archived"] || isUnread && row["unread"] == 0 ? .over : hides || row["locked"] ? .hidden : .shown
            }
            func tidied<Item>(_ part: Glance.Part<Item>, _ fate: (Item) throws -> Fate) rethrows -> Glance.Part<Item> {
                let fates = try part.first.map(fate)
                return .init(zip(part.first, fates).filter { $1 == .shown }.map(\.0), count: part.count - fates.count { $0 == .over })
            }
            return try Glance(
                questions: tidied(glance.questions) {
                    closed.contains($0.block) || answered.contains(OutboxItem.id(ofBlock: $0.block)) ? .over : try fate($0.conversation)
                },
                work: tidied(glance.work) { try fate($0.conversation) },
                unread: tidied(glance.unread) { try fate($0.conversation, isUnread: true) })
        }
    }
}
