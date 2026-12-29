import Foundation

// The names of the models. The CLIs do not always give one: opencode only has ids, and an answer may say a dated id, or one with an
// effort, that is in no list.

extension Backend {
    /// « Sonnet 5.6 » for `claude-sonnet-5-6-20260101`, « GPT-6 Codex » for `openai/gpt-6-codex`. A name stays as it is.
    public static func modelName(_ id: String) -> String { ModelID(id).name }

    /// That of its list if it is there, maybe under a longer id.
    public func modelName(_ id: String) -> String {
        if let known = models.first(where: { $0.id == id }) { return known.label }
        let wanted = ModelID(id, of: name)
        return models.first { ModelID($0.id, of: name).base == wanted.base }?.label ?? wanted.name
    }

    /// Itself, with a name for each model that only has an id. Two that would have the same say what sets them apart.
    var named: Backend {
        let unnamed = models.filter { $0.label.isEmpty || $0.label == $0.id }
        guard !unnamed.isEmpty else { return self }
        let ids = Dictionary(unnamed.map { ($0.id, ModelID($0.id)) }) { first, _ in first }
        func count(_ name: (ModelID) -> String) -> [String: Int] { ids.values.reduce(into: [:]) { $0[name($1), default: 0] += 1 } }
        let names = count(\.name), longer = count(\.nameWithProvider)
        var copy = self
        for index in models.indices {
            guard let id = ids[models[index].id] else { continue }
            copy.models[index].label = names[id.name] == 1 ? id.name : longer[id.nameWithProvider] == 1 ? id.nameWithProvider : id.fullName
        }
        return copy
    }
}

/// `openrouter/anthropic/claude-sonnet-5-6-20260101[1m]`, in parts.
private struct ModelID {
    /// `openrouter/anthropic`
    let provider: String
    /// `claude-sonnet-5-6`
    let core: String
    /// `20260101`, `1m`: what an id says more than its model.
    let details: [String]

    /// Only Antigravity puts the effort in its ids: `max` is a part of the name of other models.
    init(_ id: String, of engine: String = "") {
        guard !id.contains(where: \.isWhitespace) else {  // a name
            (provider, core, details) = ("", id, [])
            return
        }
        var rest = id[...], details: [String] = []
        if let slash = rest.lastIndex(of: "/"), rest[slash...].count > 1 {
            provider = String(rest[..<slash])
            rest = rest[rest.index(after: slash)...]
        } else {
            provider = ""
        }
        func cut(_ found: Regex<(Substring, Substring)>.Match?) -> Bool {
            guard let found, found.range.lowerBound > rest.startIndex else { return false }
            details.insert(String(found.1), at: 0)
            rest = rest[..<found.range.lowerBound]
            return true
        }
        while cut(rest.firstMatch(of: /#(.+)$/)) || cut(rest.firstMatch(of: /\[(\w+)\]$/)) || cut(rest.firstMatch(of: /[-@](\d{8}|\d{4}-\d\d-\d\d|latest)$/))
            || engine == "agy" && cut(rest.firstMatch(of: /-(low|medium|high|xhigh|max)$/)) {}
        (core, self.details) = (String(rest), details)
    }

    var base: String { provider.isEmpty ? core : "\(provider)/\(core)" }

    var name: String {
        if core.contains(where: \.isWhitespace) { return core }
        if let found = core.wholeMatch(of: /claude-([a-z]+)-(\d{1,2})(?:[-.](\d{1,2}))?/) {
            return "\(found.1.capitalized) \(found.2)" + (found.3.map { ".\($0)" } ?? "")
        }
        if let found = core.wholeMatch(of: /claude-(\d{1,2})(?:[-.](\d{1,2}))?-([a-z]+)/) {
            return "\(found.3.capitalized) \(found.1)" + (found.2.map { ".\($0)" } ?? "")
        }
        var words: [String] = []
        for part in core.split(whereSeparator: { "-_:".contains($0) }) {
            // `4-5` is a version, unlike `0905`.
            if part.wholeMatch(of: /\d{1,2}/) != nil, words.last?.wholeMatch(of: /\d{1,2}/) != nil {
                words[words.count - 1] += ".\(part)"
            } else if words.last == "GPT", part.first?.isNumber == true {
                words[words.count - 1] += "-\(part)"
            } else {
                words.append(Self.word(part))
            }
        }
        return words.isEmpty ? core : words.joined(separator: " ")
    }

    var nameWithProvider: String { provider.isEmpty ? name : "\(name) · \(Self.provider(provider))" }

    var fullName: String {
        details.isEmpty ? nameWithProvider : "\(nameWithProvider) (\(details.map { $0.wholeMatch(of: /\d+[km]/) != nil ? $0.uppercased() : $0 }.joined(separator: ", ")))"
    }

    private static let words = ["gpt": "GPT", "glm": "GLM", "oss": "OSS", "ai": "AI", "deepseek": "DeepSeek", "minimax": "MiniMax",
                                "openai": "OpenAI", "opencode": "opencode", "openrouter": "OpenRouter", "xai": "xAI", "github": "GitHub"]

    private static func word(_ part: some StringProtocol) -> String {
        let text = String(part)
        if let known = words[text.lowercased()] { return known }
        if text.wholeMatch(of: /o\d/) != nil { return text }  // OpenAI’s
        if text.wholeMatch(of: /\d+(\.\d+)?[bkm]/) != nil { return text.uppercased() }  // `70b`
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func provider(_ id: String) -> String {
        id.split(separator: "/").map { $0.split(separator: "-").map(word).joined(separator: " ") }.joined(separator: " / ")
    }
}
