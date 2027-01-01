import Foundation

// The names of the models, and where they come from. The CLIs do not always give a name: an older server only has the ids of opencode, and
// an answer may say a dated id, or one with an effort, that is in no list.

/// Who gives a model, and how it is paid: « DeepSeek · Clé API ». The same model may come from several of them.
public struct ModelSource: Hashable, Sendable {
    public let id: String
    public let name: String
    public let payment: Backend.Model.Payment?

    public var title: String {
        let paid: String? = switch payment {
        case .key: String(localized: "Clé API", bundle: .module)
        case .account: String(localized: "Compte", bundle: .module)
        case .subscription: String(localized: "Abonnement", bundle: .module)
        case .free: String(localized: "Gratuit", bundle: .module)
        case .unknown, nil: nil
        }
        return paid.map { "\(name) · \($0)" } ?? name
    }
}

extension Backend.Model {
    /// Null for an engine that has one provider, whose ids do not say it.
    public var source: ModelSource? {
        guard let id = ModelID(id).source else { return nil }
        return ModelSource(id: id, name: provider ?? ModelID.provider(id), payment: payment)
    }

    /// Where it is shown alone: « DeepSeek V4.1 Flash · OpenCode · Gratuit ».
    public var fullName: String { source.map { "\(label) · \($0.title)" } ?? label }
}

extension Backend {
    /// « Sonnet 5.6 » for `claude-sonnet-5-6-20260101`, « GPT-6 Codex » for `openai/gpt-6-codex`. A name stays as it is.
    public static func modelName(_ id: String) -> String { ModelID(id).name }

    /// That of its list if it is there, maybe under a longer id.
    public func model(_ id: String) -> Model {
        if let known = models.first(where: { $0.id == id }) { return known }
        let wanted = ModelID(id, of: name)
        if let known = models.first(where: { ModelID($0.id, of: name).base == wanted.base }) { return known }
        return Model(id: id, label: wanted.name, provider: wanted.source.flatMap { source in models.first { $0.source?.id == source }?.provider })
    }

    /// Itself, with a name for each model that only has an id. Two of one source that would have the same say what sets them apart.
    var named: Backend {
        var copy = self, count: [[String?]: Int] = [:]
        for index in models.indices {
            let model = models[index]
            if let name = model.name { copy.models[index].label = ModelID.tidy(name) }
            else if model.label.isEmpty || model.label == model.id { copy.models[index].label = ModelID(model.id).name }
            if model.payment == .free { copy.models[index].label.replace(/\s+(?:Free|\(free\))$/.ignoresCase(), with: "") }  // its source says it
            count[copy.models[index].key, default: 0] += 1
        }
        for index in models.indices where models[index].source != nil && count[copy.models[index].key] != 1 {
            copy.models[index].label = ModelID(models[index].id).detailed(copy.models[index].label)
        }
        return copy
    }
}

extension Backend.Model {
    fileprivate var key: [String?] { [label, source?.id, payment?.rawValue] }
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

    /// `openrouter`, which asks another one for its models: `anthropic`.
    var source: String? { provider.split(separator: "/").first.map(String.init) }

    /// With what the id says more.
    func detailed(_ name: String) -> String {
        let maker = provider.split(separator: "/").dropFirst().joined(separator: "/")
        let more = (maker.isEmpty ? [] : [Self.provider(maker)]) + details.map { $0.wholeMatch(of: /\d+[km]/) != nil ? $0.uppercased() : $0 }
        return more.isEmpty ? name : "\(name) (\(more.joined(separator: ", ")))"
    }

    /// A name that somebody wrote: only its words without any capital change, as in « Hy4 flash ».
    static func tidy(_ name: String) -> String {
        name.split(separator: " ").map { $0.wholeMatch(of: /[a-z]+/) != nil ? word($0) : String($0) }.joined(separator: " ")
    }

    private static let words = ["oss": "OSS", "ai": "AI", "deepseek": "DeepSeek", "minimax": "MiniMax",
                                "openai": "OpenAI", "opencode": "OpenCode", "openrouter": "OpenRouter", "xai": "xAI", "github": "GitHub"]

    private static func word(_ part: some StringProtocol) -> String {
        let text = String(part)
        if let known = words[text.lowercased()] { return known }
        if text.wholeMatch(of: /o\d/) != nil { return text }  // OpenAI’s
        if text.wholeMatch(of: /[b-df-hj-np-tv-xz]{2,3}/) != nil { return text.uppercased() }  // without a vowel, they are initials: GPT, VL
        if text.wholeMatch(of: /\d+(\.\d+)?[bkm]/) != nil { return text.uppercased() }  // `70b`
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func provider(_ id: String) -> String {
        id.split(separator: "/").map { $0.split(separator: "-").map(word).joined(separator: " ") }.joined(separator: " / ")
    }
}
