import Foundation

/// Which files are shown, and in what order.
public struct FileQuery: Equatable, Sendable {
    public enum Order: String, CaseIterable, Sendable { case date, name, size }

    public var text: String
    public var kind: File.Kind?
    public var folder: String?
    /// The server does not know how to look for these two.
    public var agent: String?, conversation: String?
    public var order: Order

    public init(text: String = "", kind: File.Kind? = nil, folder: String? = nil, agent: String? = nil, conversation: String? = nil,
                order: Order = .date) {
        (self.text, self.kind, self.folder, self.agent, self.conversation, self.order) = (text, kind, folder, agent, conversation, order)
    }

    public var isFiltered: Bool { kind != nil || agent != nil || conversation != nil }
    public var isNarrowed: Bool { isFiltered || !text.isEmpty }
    /// The server gives the latest first: for the rest, it takes all its pages.
    public var needsAll: Bool { order != .date || agent != nil || conversation != nil }

    /// Those to show among `files`, which are the latest first. What is in a folder is only there, unless something is looked for.
    public func pick(from files: [File], agentOf: (File) -> String?) -> [File] {
        let found = files.filter { file in
            (isNarrowed && folder == nil || file.folder == folder)
                && (text.isEmpty || file.name.localizedStandardContains(text))
                && (kind == nil || file.kind == kind)
                && (conversation == nil || file.conversation == conversation)
                && (agent == nil || agentOf(file) == agent)
        }
        return switch order {
        case .date: found
        case .name: found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: found.sorted { $0.size > $1.size }
        }
    }
}
