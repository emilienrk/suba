/// The items that are done, as the user sees them. A tap shows at once, and the last state wins: an older one that comes back
/// late, from the database or the server, must not undo what was checked since.
public struct ChecklistDraft: Equatable, Sendable {
    public private(set) var done: Set<Int>
    private var sent: [Set<Int>] = []

    public init(_ block: Block) {
        done = Self.done(block)
    }

    /// What to send.
    public mutating func toggle(_ item: Int) -> BlockAnswer {
        done.formSymmetricDifference([item])
        sent.append(done)
        return .done(done.sorted())
    }

    public mutating func receive(_ block: Block) {
        let received = Self.done(block)
        if let index = sent.firstIndex(of: received) {
            sent.removeSubrange(...index)
        } else {
            sent.removeAll()  // from another device
        }
        if sent.isEmpty { done = received }
    }

    private static func done(_ block: Block) -> Set<Int> {
        if case .done(let items)? = block.answer { Set(items) } else { [] }
    }
}
