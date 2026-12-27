import Foundation
import Observation

/// The text of an answer as the screen shows it: whole when it is read, bit by bit when it is being written.
@MainActor @Observable
public final class AnswerText {
    /// Each block is observed alone, so that writing the last one leaves the others untouched.
    @MainActor @Observable
    public final class Block: Identifiable {
        public nonisolated let id: Int
        public internal(set) var content: MarkdownBlock

        init(id: Int, content: MarkdownBlock) {
            self.id = id
            self.content = content
        }
    }

    /// The end of the last block, while it is being written.
    public struct Tail: Equatable, Sendable {
        /// The very last characters, which only have their place yet. A line that fills up may send its last word to the next
        /// one, or take it back: that has to be over before anyone sees the word.
        public var hidden = 0
        /// How many of those before them are still fading in.
        public var fading = 0

        public init() {}
    }

    public private(set) var blocks: [Block]
    public private(set) var isWriting: Bool
    public private(set) var tail = Tail()

    @ObservationIgnored private var source = ""
    @ObservationIgnored private var pending: Substring = ""
    @ObservationIgnored private var live = LiveMarkdown()
    @ObservationIgnored private var settled = 0
    @ObservationIgnored private var pace = Pace()
    /// How much of the source is in the blocks, and not to be seen yet.
    @ObservationIgnored private var ahead = 0
    /// The agent has nothing to add. The screen may still have to show some of it.
    @ObservationIgnored public private(set) var isOver = false
    /// The blocks that were written before anyone looked.
    @ObservationIgnored public private(set) var firstBlocks = 0
    /// The last blocks, once they are known.
    @ObservationIgnored private var end: [MarkdownBlock]?
    /// The blocks that changed since `takeChanged`: their rows have another height.
    @ObservationIgnored private var changed: Set<Int> = []

    private static let fadeLength = 12
    /// About three words, laid out by pieces rather than at each frame.
    private static let leastAhead = 12, mostAhead = 24, longestWord = 24

    public init(finished blocks: [MarkdownBlock]) {
        self.blocks = blocks.enumerated().map { Block(id: $0, content: $1) }
        isWriting = false
    }

    /// `text` is what was written before anyone looked: it is shown at once.
    public init(writing text: String = "") {
        blocks = []
        isWriting = true
        guard !text.isEmpty else { return }
        source = text
        live.append(text)
        show(live.blocks, from: 0)
        settled = live.settled.count
        firstBlocks = blocks.count
    }

    /// Nothing was received: there may be some that the screen does not show yet.
    public var isEmpty: Bool { source.isEmpty && blocks.isEmpty }

    /// There is text that the screen does not show yet.
    public var isBehind: Bool { isWriting && (!pace.isIdle || isOver) }

    /// `text` is the whole answer as it is known now. What it adds comes little by little. When the agent started again on
    /// something else, the new text takes the place of the old one, and this returns true.
    @discardableResult
    public func follow(_ text: String) -> Bool {
        let isAnother = !text.utf8.starts(with: source.utf8)
        if isAnother {
            (source, pending, live, settled, pace, tail, ahead) = ("", "", LiveMarkdown(), 0, Pace(), Tail(), 0)
            changed.formUnion(blocks.indices)  // their rows are empty
            blocks.removeAll()
            firstBlocks = 0
        }
        let added = String(decoding: text.utf8.dropFirst(source.utf8.count), as: UTF8.self)
        if !added.isEmpty { receive(added) }
        return isAnother
    }

    public func receive(_ text: String) {
        source += text
        pending = Substring(String(pending) + text)
        pace.receive(text.count)
    }

    /// `blocks` are those of the whole text, parsed away from the main thread.
    public func finish(_ blocks: [MarkdownBlock]? = nil) {
        isOver = true
        end = blocks
        pace.finish()
    }

    /// The same, with the whole answer. False when it is not what was being shown, even by a space: following it would write on the
    /// screen, a second time, what the user has read.
    public func finish(_ text: String, _ blocks: [MarkdownBlock]) -> Bool {
        if text.utf8.starts(with: source.utf8) {
            follow(text)
        } else if text.isEmpty || !source.utf8.starts(with: text.utf8) {
            return false
        }
        finish(blocks)
        return true
    }

    public func takeChanged() -> Set<Int> {
        defer { changed.removeAll() }
        return changed
    }

    /// Below the screen, nobody sees the text come: a piece of it shows at once, small enough for one frame.
    @discardableResult
    public func catchUp(_ characters: Int = 400) -> Bool {
        guard isWriting else { return false }
        pace = Pace()
        (tail, ahead) = (Tail(), 0)
        if !pending.isEmpty { layOut(characters) }
        if !pending.isEmpty { pace.receive(pending.count) }  // in case it comes on screen now
        if isOver, pending.isEmpty { close() }
        return true
    }

    /// Shows what `seconds` allow. False when nothing moved.
    @discardableResult
    public func advance(_ seconds: Double, animated: Bool = true) -> Bool {
        guard isWriting else { return false }
        guard animated else {
            let hasMore = !pending.isEmpty || tail != Tail()
            catchUp(.max)
            return hasMore || !isWriting
        }
        let count = pace.advance(seconds)
        var new = tail
        if count > 0 {
            ahead -= count
            new.hidden = max(new.hidden - count, 0)
            if !pending.isEmpty, ahead < Self.leastAhead { new.hidden += layOutAhead() }
            new.hidden = min(new.hidden, max(ahead, 0))  // the marks of Markdown take no place
        }
        new.fading = count > 0 ? min(new.fading + count, Self.fadeLength) : pace.isIdle ? max(new.fading - 1, 0) : new.fading
        let moved = count > 0 || new != tail
        if new != tail { tail = new }
        if isOver, pace.isIdle, tail == Tail() {
            close()
            return true
        }
        return moved
    }

    /// Up to the end of a word, and returns how many characters it adds to the end of the last block. What is not text wrapped
    /// in lines has no word to wait for.
    private func layOutAhead() -> Int {
        let isText = blocks.last.map { $0.content.wrappedLength != nil } ?? true
        let wanted = max((isText ? Self.mostAhead : 0) - ahead, 0)
        guard wanted > 0 else { return 0 }
        let end = pending.index(pending.startIndex, offsetBy: wanted, limitedBy: pending.endIndex) ?? pending.endIndex
        let word = isText ? pending[end...].prefix(Self.longestWord).firstIndex(where: \.isWhitespace) ?? end : end
        let characters = pending.distance(from: pending.startIndex, to: word)
        let last = blocks.count, before = blocks.last?.content.wrappedLength ?? 0
        layOut(characters)
        ahead += characters
        let after = blocks.last?.content.wrappedLength ?? 0
        return max(blocks.count > last ? after : after - before, 0)
    }

    private func layOut(_ count: Int) {
        let end = pending.index(pending.startIndex, offsetBy: count, limitedBy: pending.endIndex) ?? pending.endIndex
        live.append(pending[..<end])
        pending = pending[end...]
        show(live.settled + live.open, from: settled)
        settled = live.settled.count
    }

    private func close() {
        show(end ?? MarkdownParser.blocks(source), from: 0)  // what the end changes above, such as the address of a link
        isWriting = false
    }

    private func show(_ new: [MarkdownBlock], from start: Int) {
        for index in start..<new.count {
            if index == blocks.count {
                blocks.append(Block(id: index, content: new[index]))
            } else if blocks[index].content != new[index] {
                blocks[index].content = new[index]
            } else {
                continue
            }
            changed.insert(index)
        }
        if blocks.count > new.count { blocks.removeLast(blocks.count - new.count) }
    }
}

extension MarkdownBlock {
    /// The length of its last text, when it is wrapped in lines.
    fileprivate var wrappedLength: Int? {
        switch self {
        case .paragraph(let text), .heading(_, let text): text.characters.count
        case .list(let list): list.items.last.map { $0.blocks.last.map { $0.wrappedLength } ?? 0 } ?? 0
        case .quote(let blocks): blocks.last.map { $0.wrappedLength } ?? 0
        case .code, .table, .image, .rule: nil
        }
    }
}
