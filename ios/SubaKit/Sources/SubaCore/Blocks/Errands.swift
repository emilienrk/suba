import Foundation

/// What adds to the calendar and to the reminders, and changes them. The app has the real ones.
public protocol Organizing: Sendable {
    /// Returns once it is there for good, with what the agent is told.
    func add(_ request: Block.PhoneRequest) async throws -> [String: JSON]
    /// The same thing, if it was done since then.
    func added(_ request: Block.PhoneRequest, since: Date) async throws -> [String: JSON]?
}

/// The iPhone cannot do it, and trying again would change nothing: the agent is told why. Any other error is worth another try.
public struct PhoneProblem: Error {
    public let answer: BlockAnswer

    public static let notAllowed = PhoneProblem(answer: .notAllowed)

    public static func impossible(_ why: String) -> PhoneProblem { PhoneProblem(answer: .error(why)) }
}

/// Does what the user approved, once. A reminder that is there twice is worse than one that is missing, and iOS may stop the app
/// between the adding and the answer: the request is then still open, and the user approves it again. So each request is written
/// down before anything is added for it.
@MainActor
public final class Errands {
    private struct Entry: Codable {
        var startedAt: Date
        /// What was added. Null: the app may have stopped before, or after.
        var result: [String: JSON]?
    }

    /// Longer than a request stays of any interest.
    private static let keptFor: TimeInterval = 90 * 24 * 3_600

    private let organizer: any Organizing
    private let file: URL
    /// By block.
    private var entries: [String: Entry]
    private var running: [String: Task<BlockAnswer, any Error>] = [:]

    /// `folder` is the one of the client, which it erases.
    public init(_ organizer: any Organizing, folder: URL) {
        self.organizer = organizer
        file = folder.appending(path: "errands.json")
        let known = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = known.filter { $0.value.startedAt.timeIntervalSinceNow > -Self.keptFor }
    }

    /// The same block may come from its card and from its notification, even at the same time.
    public func add(_ request: Block.PhoneRequest, for block: String) async throws -> BlockAnswer {
        if let task = running[block] { return try await task.value }
        let task = Task { try await once(request, block) }
        running[block] = task
        defer { running[block] = nil }
        return try await task.value
    }

    private func once(_ request: Block.PhoneRequest, _ block: String) async throws -> BlockAnswer {
        if let result = entries[block]?.result { return .result(result) }
        do {
            let result: [String: JSON]
            if let entry = entries[block], let found = try await organizer.added(request, since: entry.startedAt) {
                result = found
            } else {
                if entries[block] == nil { try keep(Entry(startedAt: .now), block) }  // or nothing is added
                result = try await organizer.add(request)
            }
            entries[block]?.result = result
            try? keep(entries[block], block)
            return .result(result)
        } catch let problem as PhoneProblem {
            return problem.answer
        }
    }

    private func keep(_ entry: Entry?, _ block: String) throws {
        var entries = entries
        entries[block] = entry
        try JSONEncoder().encode(entries).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        self.entries = entries
    }
}
