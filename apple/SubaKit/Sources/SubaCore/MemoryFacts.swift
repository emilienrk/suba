import Foundation

extension Memory.Fact {
    /// A line that an agent wrote to part the facts, and that is none.
    public var isTitle: Bool { text.hasPrefix("#") }

    /// As the user reads it: an agent may write Markdown there.
    public var words: String { Self.words(text) }

    public static func words(_ line: String) -> String {
        let marks = line.hasPrefix("#") ? line.prefix { $0 == "#" } : line.prefix(["- ", "* "].contains(line.prefix(2)) ? 1 : 0)
        return line.dropFirst(marks.count).trimmingCharacters(in: .whitespaces)
    }
}

extension Memory.Document {
    /// What the server writes in a file that has nothing yet.
    private static let nothing: Set = ["Nothing is known about the user yet.", "Nothing yet."]

    public var known: [Memory.Fact] { facts.filter { !Self.nothing.contains($0.text) } }

    /// The whole file with another line in the place of `old`: added at the end without `old`, and removed without `new`.
    /// Null when the line is not there any more.
    func text(replacing old: String?, with new: String?) -> String? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !Self.nothing.contains($0) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        if let old {
            guard let place = lines.firstIndex(of: old) else { return nil }
            lines.replaceSubrange(place...place, with: new.map { [$0] } ?? [])
        } else if let new {
            lines.append(new)
        }
        return lines.joined(separator: "\n")
    }
}

extension Memory {
    /// Those of an agent, or the general ones.
    public func files(of agent: String?) -> [Document] {
        guard let agent else { return files }
        return agents?.first { $0.id == agent }?.files ?? []
    }

    /// What the server changed in all of them, with the agent whose memory it is. The latest first.
    public var history: [(agent: String?, change: Change)] {
        let own = (agents ?? []).flatMap { one in one.changes.map { (agent: Optional(one.id), change: $0) } }
        return (changes.map { (agent: nil, change: $0) } + own).sorted { $0.change.date > $1.change.date }
    }
}

extension API {
    /// Another text for a fact, a new one without `old`, or none any more without `new`. The file is read again first: an agent
    /// may have changed it since. `conflict`: this fact was.
    public func changeFact(of agent: String? = nil, in file: String, from old: String?, to new: String?) async throws -> Memory {
        let new = new?.tidy
        guard let text = try await memory().files(of: agent).first(where: { $0.name == file })?.text(replacing: old, with: new) else {
            throw APIError(code: .conflict, message: "this fact has changed since", status: 409)
        }
        return try await changeMemory(of: agent, file: file, text: text)
    }
}
