import Foundation

/// What was heard so far. The last words can still change, while the next ones make their meaning clearer.
public struct DictatedText: Equatable, Sendable {
    public private(set) var settled = ""
    public private(set) var changing = ""

    public init() {}

    public var text: String { (settled + changing).trimmed }

    public mutating func receive(_ words: String, isFinal: Bool) {
        if isFinal {
            settled += words
            changing = ""
        } else {
            changing = words
        }
    }

    /// `before` is what the field held when the dictation began.
    public func added(to before: String) -> String {
        guard !text.isEmpty else { return before }
        let isApart = before.isEmpty || before.last?.isWhitespace == true
        return before + (isApart ? "" : " ") + text
    }
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
