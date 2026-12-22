import Foundation

/// The Markdown of an answer being written. Only its last block is parsed again when text comes.
public struct LiveMarkdown: Sendable {
    /// Blocks that later text cannot change.
    public private(set) var settled: [MarkdownBlock] = []
    /// What the last block gives, usually one block, and none while its beginning is ambiguous.
    public private(set) var open: [MarkdownBlock] = []
    private var tail = ""

    public init() {}

    public var blocks: [MarkdownBlock] { settled + open }

    public mutating func append(_ text: some StringProtocol) {
        tail += text
        let (blocks, lastLine) = MarkdownParser.parse(OpenEnding.close(tail))
        guard blocks.count > 1 else {
            open = blocks
            return
        }
        settled += blocks.dropLast()
        open = [blocks[blocks.count - 1]]
        tail = String(tail[tail.start(ofLine: lastLine)...])
    }
}

extension String {
    fileprivate func start(ofLine line: Int) -> String.Index {
        var index = utf8.startIndex
        for _ in 0..<line {
            guard let newline = utf8[index...].firstIndex(of: UInt8(ascii: "\n")) else { break }
            index = utf8.index(after: newline)
        }
        return index
    }
}
