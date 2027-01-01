import Foundation

/// By engine, the models that the user pinned, those that they hid, and the usual efforts. A model that is new to an engine is shown.
public struct ModelChoices: Codable, Equatable, Sendable {
    private struct Engine: Codable, Equatable {
        var pinned: [String] = [], hidden: [String] = []
        /// When neither the conversation, the agent nor the model says one.
        var effort: String?
        /// By model.
        var efforts: [String: String] = [:]

        init() {}

        init(from decoder: Decoder) throws {  // the choices that stayed on the device have no effort
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pinned = try container.decodeIfPresent([String].self, forKey: .pinned) ?? []
            hidden = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
            effort = try container.decodeIfPresent(String.self, forKey: .effort)
            efforts = try container.decodeIfPresent([String: String].self, forKey: .efforts) ?? [:]
        }
    }

    private var engines: [String: Engine] = [:]

    public init() {}

    public init(from decoder: Decoder) throws { engines = try decoder.singleValueContainer().decode([String: Engine].self) }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(engines)
    }

    /// Nothing was ever chosen.
    public var isEmpty: Bool { engines.isEmpty }

    /// In the order of the engine. `default` is not a model.
    public func pinned(of engine: Backend) -> [Backend.Model] { models(of: engine) { engines[engine.name]?.pinned.contains($0) == true } }
    public func hidden(of engine: Backend) -> [Backend.Model] { models(of: engine) { engines[engine.name]?.hidden.contains($0) == true } }

    /// Neither pinned nor hidden. The one that is `chosen` always shows.
    public func others(of engine: Backend, chosen: String? = nil) -> [Backend.Model] {
        let known = engines[engine.name] ?? Engine()
        return models(of: engine) { !known.pinned.contains($0) && (!known.hidden.contains($0) || $0 == chosen) }
    }

    /// Those of one source.
    public struct Group: Identifiable, Equatable, Sendable {
        public let source: ModelSource?
        public var models: [Backend.Model]

        public var id: ModelSource? { source }
    }

    /// The same as `others`, by source: what the user pays first, and the free ones last.
    public func groups(of engine: Backend, chosen: String? = nil) -> [Group] {
        Dictionary(grouping: others(of: engine, chosen: chosen), by: \.source).map { Group(source: $0, models: $1) }.sorted {
            guard let first = $0.source, let second = $1.source else { return $0.source == nil && $1.source != nil }
            let isFree = (first.payment == .free, second.payment == .free)
            return isFree.0 == isFree.1 ? first.title.localizedStandardCompare(second.title) == .orderedAscending : isFree.1
        }
    }

    public mutating func pin(_ model: String, of engine: Backend, _ isPinned: Bool = true) { move([model], of: engine, pinned: isPinned, hidden: false) }
    public mutating func hide(_ model: String, of engine: Backend, _ isHidden: Bool = true) { move([model], of: engine, pinned: false, hidden: isHidden) }

    /// All but the pinned ones.
    public mutating func hideOthers(of engine: Backend) { move(others(of: engine).map(\.id), of: engine, pinned: false, hidden: true) }
    public mutating func showAll(of engine: Backend) { engines[engine.name]?.hidden = [] }

    /// That of a model, or of the whole engine without one. Null: nothing was chosen there.
    public func effort(_ model: String? = nil, of engine: Backend) -> String? {
        let known = engines[engine.name]
        return if let model { known?.efforts[model] } else { known?.effort }
    }

    public mutating func setEffort(_ effort: String?, for model: String? = nil, of engine: Backend) {
        if let model { engines[engine.name, default: Engine()].efforts[model] = effort } else { engines[engine.name, default: Engine()].effort = effort }
    }

    private func models(of engine: Backend, where isWanted: (String) -> Bool) -> [Backend.Model] {
        engine.models.filter { $0.id != "default" && isWanted($0.id) }
    }

    private mutating func move(_ models: [String], of engine: Backend, pinned: Bool, hidden: Bool) {
        var known = engines[engine.name] ?? Engine()
        known.pinned.removeAll(where: models.contains)
        known.hidden.removeAll(where: models.contains)
        if pinned { known.pinned += models }
        if hidden { known.hidden += models }
        engines[engine.name] = known
    }
}
