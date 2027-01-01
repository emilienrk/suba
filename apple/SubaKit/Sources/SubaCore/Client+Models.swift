import Foundation

extension Client {
    /// Where the choices of a device stay, as long as its server is too old to keep them.
    public nonisolated static let modelChoicesKey = "models"

    /// What is pinned, hidden, and the usual efforts: the same on all the devices.
    public var modelChoices: ModelChoices { wantedChoices ?? settings?.modelChoices ?? localChoices }

    /// The server is too old to know of the efforts.
    public var keepsEfforts: Bool { settings?.modelChoices != nil }

    /// It shows at once. When the server refuses, what it has comes back, and `refused` says why.
    public func change(_ choices: ModelChoices, refused: @escaping @MainActor (any Error) -> Void) {
        guard settings?.modelChoices != nil else { return keepLocal(choices) }
        let isSending = wantedChoices != nil
        wantedChoices = choices
        guard !isSending else { return }  // the one that is leaving takes it along
        Task {
            defer { wantedChoices = nil }
            do {
                while let next = wantedChoices {
                    try await keep(api.choose(next))
                    if wantedChoices == next { break }
                }
            } catch {
                refused(error)
            }
        }
    }

    /// Once connected: the first device whose server has none gives its own.
    func shareModelChoices() async {
        guard var settings = try? store.catalog().settings else { return }
        do {
            if settings.modelChoices == nil {  // the server may have been updated since it gave them
                settings = try await api.settings()
                guard settings.modelChoices != nil else { return }
                try await keep(settings)
            }
            if settings.modelChoices?.isEmpty == true, !localChoices.isEmpty { try await keep(api.choose(localChoices)) }
            keepLocal(ModelChoices())
        } catch {}  // the next connection tries again
    }

    private func keepLocal(_ choices: ModelChoices) {
        localChoices = choices
        if choices.isEmpty {
            defaults.removeObject(forKey: Self.modelChoicesKey)
        } else if let data = try? JSONEncoder().encode(choices) {
            defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.modelChoicesKey)
        }
    }

    static func localChoices(_ defaults: UserDefaults) -> ModelChoices {
        let text = defaults.string(forKey: modelChoicesKey) ?? ""
        return (try? JSONDecoder().decode(ModelChoices.self, from: Data(text.utf8))) ?? ModelChoices()
    }

    // MARK: Their names

    /// As the user reads it, whatever says it: a choice, an answer or an older device.
    public func model(_ id: String, of engine: String) -> Backend.Model {
        backends.first { $0.name == engine }?.model(id) ?? Backend.Model(id: id, label: Backend.modelName(id))
    }

    /// The last list, for the names to be there from the start. Not when it would say that no engine can answer: it may be over.
    static func keptBackends(_ folder: URL?) -> [Backend] {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: backendsFile)),
              let backends = try? JSONDecoder().decode([Backend].self, from: data), backends.contains(where: \.isReady) else { return [] }
        return backends
    }

    func keepBackends(_ backends: [Backend]) {
        guard let folder else { return }
        try? JSONEncoder().encode(backends).write(to: folder.appending(path: Self.backendsFile), options: .atomic)
    }

    private static let backendsFile = "backends.json"
}
