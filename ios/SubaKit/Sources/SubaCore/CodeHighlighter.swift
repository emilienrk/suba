import Foundation
import JavaScriptCore
import Synchronization

public struct CodePiece: Equatable, Sendable {
    public enum Kind: Sendable { case plain, keyword, string, number, comment, name }

    public var kind: Kind
    public var text: String
}

/// highlight.js, away from the main thread. The Swift packages around it turn its HTML into text with Apple's importer,
/// which only runs on the main thread and holds it for 300 ms the first time.
public actor CodeHighlighter {
    public static let shared = CodeHighlighter()

    private var highlighter: JSValue?
    private let known = Mutex<[String: [CodePiece]]>([:])

    /// What has been colored already, for a row that comes back on screen.
    public nonisolated func known(_ code: String, language: String) -> [CodePiece]? {
        known.withLock { $0[language + "\n" + code] }
    }

    /// Null when the language is unknown.
    public func pieces(_ code: String, language: String) -> [CodePiece]? {
        if let pieces = known(code, language: language) { return pieces }
        guard let highlighter = highlighter ?? load(),
              highlighter.invokeMethod("getLanguage", withArguments: [language])?.isObject == true,
              let html = highlighter.invokeMethod("highlight", withArguments: [code, ["language": language, "ignoreIllegals": true]])?
                  .objectForKeyedSubscript("value"), html.isString
        else { return nil }
        let pieces = Self.pieces(html: html.toString())
        // A piece of text lost on the way would be worse than no colors.
        guard pieces.map(\.text).joined() == code else { return nil }
        known.withLock {
            if $0.count > 200 { $0.removeAll() }
            $0[language + "\n" + code] = pieces
        }
        return pieces
    }

    private func load() -> JSValue? {
        guard let context = JSContext(), let file = Bundle.module.url(forResource: "highlight.min", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        context.evaluateScript(script)
        highlighter = context.objectForKeyedSubscript("hljs")
        return highlighter
    }

    static func pieces(html: String) -> [CodePiece] {
        var pieces: [CodePiece] = [], kinds: [CodePiece.Kind] = [.plain]
        func add(_ text: Substring) {
            guard !text.isEmpty else { return }
            let text = text.replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"")
                .replacing("&#x27;", with: "'").replacing("&amp;", with: "&")
            if pieces.last?.kind == kinds.last! {
                pieces[pieces.count - 1].text += text
            } else {
                pieces.append(CodePiece(kind: kinds.last!, text: String(text)))
            }
        }
        var rest = html[...]
        while let start = rest.firstIndex(of: "<"), let end = rest[start...].firstIndex(of: ">") {
            add(rest[..<start])
            let tag = rest[start...end]
            if tag.hasPrefix("</") {
                if kinds.count > 1 { kinds.removeLast() }
            } else {
                kinds.append(kind(tag) ?? kinds.last!)
            }
            rest = rest[rest.index(after: end)...]
        }
        add(rest)
        return pieces
    }

    private static func kind(_ tag: Substring) -> CodePiece.Kind? {
        guard let name = tag.firstMatch(of: /hljs-([a-z-]+)/)?.1 else { return nil }
        switch name {
        case "keyword", "selector-tag", "meta", "operator", "doctag", "tag": return .keyword
        case "string", "regexp", "addition", "char": return .string
        case "number", "literal", "symbol", "bullet", "deletion": return .number
        case "comment", "quote": return .comment
        case "title", "built_in", "built", "type", "attr", "attribute", "name", "section", "property", "selector-class", "selector-id":
            return .name
        case "subst", "params": return .plain
        default: return nil
        }
    }
}
