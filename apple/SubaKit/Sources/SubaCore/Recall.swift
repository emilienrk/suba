/// The messages that the user sent, brought back in the field one after the other, as a terminal does.
public struct Recall {
    /// What was brought back last: once the user has changed it, it is a text like any other.
    private var text: String?

    public init() {}

    /// `sent` has the newest first. Null when the field has something of its own, or when there is nothing before.
    public mutating func older(than written: String, in sent: [String]) -> String? {
        guard written.isEmpty || written == text else { return nil }
        let sent = Self.distinct(sent), place = written.isEmpty ? 0 : (sent.firstIndex(of: written) ?? -1) + 1
        guard sent.indices.contains(place) else { return nil }
        text = sent[place]
        return text
    }

    /// Empty after the newest one.
    public mutating func newer(than written: String, in sent: [String]) -> String? {
        guard !written.isEmpty, written == text else { return nil }
        let sent = Self.distinct(sent), place = sent.firstIndex(of: written) ?? 0
        text = place > 0 ? sent[place - 1] : nil
        return text ?? ""
    }

    /// The field has this now. What the user typed or sent is not what was brought back, even with the same words.
    public mutating func changed(to written: String) { if written != text { text = nil } }

    /// The same words sent again are only worth one step, at their latest place.
    private static func distinct(_ sent: [String]) -> [String] {
        var seen: Set<String> = []
        return sent.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
