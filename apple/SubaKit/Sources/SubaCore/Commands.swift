extension Client {
    /// What `/` offers with this engine. Asked for once: the user is typing.
    public func loadCommands(backend: String, agent: String) async {
        guard !backend.isEmpty, commands[[backend, agent]] == nil,
              let found = try? await api.commands(backend: backend, agent: agent) else { return }
        commands[[backend, agent]] = found
    }

    public func commands(backend: String, agent: String) -> [Command] { commands[[backend, agent]] ?? [] }
}
