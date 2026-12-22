import Foundation

/// Text cut in the middle of its Markdown would show its marks, then hide them, and lines would jump. This closes what is
/// open at the end, and holds back what cannot be drawn yet.
enum OpenEnding {
    // A literal is compiled again each time that it is reached: kept here, once is enough. They are never written to.
    private nonisolated(unsafe) static let bullet = /(?:[-*+]|\d+[.)])\s+/
    private nonisolated(unsafe) static let blockStart = /[\s>]*(?:[-*+]\s|\d+[.)]\s|#{1,6}\s|\|)/
    private nonisolated(unsafe) static let mark =
        /[\s>]*(?:[-+=]+|\*{1,3}|_{1,3}|#{1,6}|>|\d{1,3}[.)]?|(?:[-*+]|\d+[.)])\s+\[[ xX]?\]?)\s*/

    static func close(_ source: String) -> String {
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        if let fence = openFence(lines) {
            // The language is not known until its line ends, and one or two backticks are the beginning of the end.
            let last = lines[lines.count - 1].drop { $0 == " " || $0 == ">" }
            if fence.line == lines.count - 1 || (!last.isEmpty && last.count < 3 && last.allSatisfy { $0 == fence.mark }) {
                lines.removeLast()
            }
            return lines.joined(separator: "\n")
        }
        holdTable(&lines)
        guard let last = lines.last else { return "" }
        if isOnlyAMark(last) {
            lines.removeLast()
            return lines.joined(separator: "\n")
        }
        let paragraph = lines.lastIndex { startsBlock($0) } ?? 0
        let before = lines[..<paragraph].map { $0 + "\n" }.joined()
        return before + closeInline(lines[paragraph...].joined(separator: "\n"))
    }

    // MARK: Lines

    private static func openFence(_ lines: [Substring]) -> (line: Int, mark: Character)? {
        var open: (line: Int, mark: Character, length: Int)?
        for (number, line) in lines.enumerated() where line.utf8.contains(where: { $0 == 0x60 || $0 == 0x7E }) {  // ` or ~
            // A fence may be inside a quote or an item, on the very line of its bullet.
            let content = line.drop { " >\t".contains($0) }.trimmingPrefix(bullet)
            guard let mark = content.first, mark == "`" || mark == "~" else { continue }
            let length = content.prefix { $0 == mark }.count
            guard length >= 3 else { continue }
            let rest = content.dropFirst(length)
            if let fence = open {
                if mark == fence.mark, length >= fence.length, rest.allSatisfy(\.isWhitespace) { open = nil }
            } else if !(mark == "`" && rest.contains("`")) {
                open = (number, mark, length)
            }
        }
        return open.map { ($0.line, $0.mark) }
    }

    /// A row appears once it is whole, and a table once its second line says that it is one.
    private static func holdTable(_ lines: inout [Substring]) {
        func isRow(_ line: Substring) -> Bool { line.drop { " >\t".contains($0) }.first == "|" }
        let last = lines.count - 1
        if isRow(lines[last]) { lines.removeLast() }
        else if !lines[last].isEmpty { return }
        // An empty last line only means that the row above has just ended.
        let end = lines.last?.isEmpty == true ? lines.count - 1 : lines.count
        var start = end
        while start > 0, isRow(lines[start - 1]) { start -= 1 }
        if end - start == 1 { lines.removeSubrange(start...) }
    }

    private static func startsBlock(_ line: Substring) -> Bool {
        line.allSatisfy(\.isWhitespace) || line.prefixMatch(of: blockStart) != nil
    }

    /// "-" may become a bullet, a line, or a heading out of the paragraph above it.
    private static func isOnlyAMark(_ line: Substring) -> Bool {
        line.count < 24 && line.wholeMatch(of: mark) != nil
    }

    // MARK: Inside a paragraph

    private static func closeInline(_ text: String) -> String {
        let characters = Array(text)
        var open: [(mark: Character, count: Int, at: Int)] = []
        var end = characters.count
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "\\":
                if index + 1 == characters.count { end = index }
                index += 2
            case "`":
                let count = run(characters, at: index)
                if let close = closingTicks(characters, after: index + count, count: count) {
                    index = close + count
                    continue
                }
                // Open until the end. One backtick of two may be there already.
                var stop = characters.count
                while stop > index + count, characters[stop - 1] == "`" { stop -= 1 }
                guard stop > index + count else { return finish(characters, end: index, open: open) }
                let code = String(characters[..<stop]) + String(repeating: "`", count: count)
                return code + closers(open)
            case "*", "_", "~":
                let count = run(characters, at: index)
                let next = index + count
                let before = index > 0 ? characters[index - 1] : " ", after = next < characters.count ? characters[next] : nil
                if let top = open.last, top.mark == character, !before.isWhitespace {
                    if count < top.count, after == nil {  // half of what closes it
                        end = index
                    } else if count >= top.count {
                        open.removeLast()
                        if count > top.count, let outer = open.last, outer.mark == character, outer.count == count - top.count {
                            open.removeLast()
                        }
                    }
                } else if after == nil {
                    end = index
                } else if after?.isWhitespace == false, count <= 3, character != "~" || count == 2,
                          character != "_" || !(before.isLetter || before.isNumber) {
                    open.append((character, count, index))
                }
                index = next
            case "!" where index + 1 == characters.count:
                index += 1
            case "[":
                guard let close = closingBracket(characters, after: index) else {
                    if index > 0, characters[index - 1] == "!" { return finish(characters, end: index - 1, open: open) }
                    guard index + 1 < characters.count else { return finish(characters, end: index, open: open) }
                    // The words of the link come first, its address later.
                    let inside = closeInline(String(characters[(index + 1)...]))
                    return String(characters[...index]) + inside + "](suba:pending)" + closers(open)
                }
                let isUnfinished = close + 1 == characters.count
                    || (characters[close + 1] == "(" && !characters[(close + 1)...].contains(")"))
                if isUnfinished {
                    if index > 0, characters[index - 1] == "!" { return finish(characters, end: index - 1, open: open) }
                    return String(characters[...close]) + "(suba:pending)" + closers(open)
                }
                index += 1
            default:
                index += 1
            }
        }
        return finish(characters, end: end, open: open.filter { $0.at < end })
    }

    /// Marks close only against a word: the spaces before them go.
    private static func finish(_ characters: [Character], end: Int, open: [(mark: Character, count: Int, at: Int)]) -> String {
        guard !open.isEmpty else { return String(characters[..<end]) }
        var end = end
        while end > 0, characters[end - 1].isWhitespace { end -= 1 }
        return String(characters[..<end]) + closers(open)
    }

    private static func closers(_ open: [(mark: Character, count: Int, at: Int)]) -> String {
        open.reversed().map { String(repeating: $0.mark, count: $0.count) }.joined()
    }

    private static func run(_ characters: [Character], at start: Int) -> Int {
        var end = start
        while end < characters.count, characters[end] == characters[start] { end += 1 }
        return end - start
    }

    private static func closingTicks(_ characters: [Character], after start: Int, count: Int) -> Int? {
        var index = start
        while index < characters.count {
            guard characters[index] == "`" else { index += 1; continue }
            let length = run(characters, at: index)
            if length == count { return index }
            index += length
        }
        return nil
    }

    private static func closingBracket(_ characters: [Character], after start: Int) -> Int? {
        var depth = 0
        for index in start..<characters.count {
            if characters[index] == "[" { depth += 1 }
            if characters[index] == "]" { depth -= 1; if depth == 0 { return index } }
        }
        return nil
    }
}
