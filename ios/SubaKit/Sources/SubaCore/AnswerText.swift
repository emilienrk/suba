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

    public private(set) var blocks: [Block]
    public private(set) var isWriting: Bool
    /// How many of the last characters are still fading in.
    public private(set) var fading = 0

    @ObservationIgnored private var source = ""
    @ObservationIgnored private var pending: Substring = ""
    @ObservationIgnored private var live = LiveMarkdown()
    @ObservationIgnored private var settled = 0
    @ObservationIgnored private var pace = Pace()
    /// The agent has nothing to add. The screen may still have to show some of it.
    @ObservationIgnored public private(set) var isOver = false
    /// The last blocks, once they are known.
    @ObservationIgnored private var end: [MarkdownBlock]?
    /// The blocks that changed since `takeChanged`: their rows have another height.
    @ObservationIgnored private var changed: Set<Int> = []

    private static let fadeLength = 12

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
    }

    /// There is text that the screen does not show yet.
    public var isBehind: Bool { isWriting && (!pace.isIdle || isOver) }

    /// `text` is the whole answer as it is known now. What it adds comes little by little. When the agent started again on
    /// something else, the new text takes the place of the old one.
    public func follow(_ text: String) {
        if !text.utf8.starts(with: source.utf8) {
            (source, pending, live, settled, pace, fading) = ("", "", LiveMarkdown(), 0, Pace(), 0)
            blocks.removeAll()
        }
        let added = String(decoding: text.utf8.dropFirst(source.utf8.count), as: UTF8.self)
        if !added.isEmpty { receive(added) }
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

    public func takeChanged() -> Set<Int> {
        defer { changed.removeAll() }
        return changed
    }

    /// Below the screen, nobody sees the text come: a piece of it shows at once, small enough for one frame.
    @discardableResult
    public func catchUp(_ characters: Int = 400) -> Bool {
        guard isWriting else { return false }
        pace = Pace()
        fading = 0
        if !pending.isEmpty { reveal(characters) }
        if !pending.isEmpty { pace.receive(pending.count) }  // in case it comes on screen now
        if isOver, pending.isEmpty { close() }
        return true
    }

    /// Shows what `seconds` allow. False when nothing moved.
    @discardableResult
    public func advance(_ seconds: Double, animated: Bool = true) -> Bool {
        guard isWriting else { return false }
        let count = animated ? pace.advance(seconds) : pending.count
        if !animated { pace = Pace() }
        if count > 0, !pending.isEmpty { reveal(count) }
        let fade = !animated ? 0 : count > 0 ? min(fading + count, Self.fadeLength) : pace.isIdle ? max(fading - 1, 0) : fading
        let moved = count > 0 || fade != fading
        if fade != fading { fading = fade }
        if isOver, pace.isIdle, fading == 0 {
            close()
            return true
        }
        return moved
    }

    private func reveal(_ count: Int) {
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
