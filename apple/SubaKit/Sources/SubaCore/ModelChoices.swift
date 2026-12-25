import Foundation

/// By engine, the models that the user pinned and those that they hid. One that is new to an engine is shown.
/// As a text, to stay in the preferences of the app.
public struct ModelChoices: RawRepresentable, Equatable, Sendable {
    private struct Engine: Codable, Equatable {
        var pinned: [String] = [], hidden: [String] = []
    }

    private var engines: [String: Engine] = [:]

    public init() {}

    public init?(rawValue: String) {
        guard let engines = try? JSONDecoder().decode([String: Engine].self, from: Data(rawValue.utf8)) else { return nil }
        self.engines = engines
    }

    public var rawValue: String { (try? JSONEncoder().encode(engines)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }

    /// In the order of the engine. `default` is not a model.
    public func pinned(of engine: Backend) -> [Backend.Model] { models(of: engine) { engines[engine.name]?.pinned.contains($0) == true } }
    public func hidden(of engine: Backend) -> [Backend.Model] { models(of: engine) { engines[engine.name]?.hidden.contains($0) == true } }

    /// Neither pinned nor hidden. The one that is `chosen` always shows.
    public func others(of engine: Backend, chosen: String? = nil) -> [Backend.Model] {
        let known = engines[engine.name] ?? Engine()
        return models(of: engine) { !known.pinned.contains($0) && (!known.hidden.contains($0) || $0 == chosen) }
    }

    public mutating func pin(_ model: String, of engine: Backend, _ isPinned: Bool = true) { move([model], of: engine, pinned: isPinned, hidden: false) }
    public mutating func hide(_ model: String, of engine: Backend, _ isHidden: Bool = true) { move([model], of: engine, pinned: false, hidden: isHidden) }

    /// All but the pinned ones.
    public mutating func hideOthers(of engine: Backend) { move(others(of: engine).map(\.id), of: engine, pinned: false, hidden: true) }
    public mutating func showAll(of engine: Backend) { engines[engine.name]?.hidden = [] }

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
