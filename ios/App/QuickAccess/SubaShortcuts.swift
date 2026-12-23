import AppIntents
import SubaCore

/// What Siri, Spotlight, Raccourcis and the settings of the Action button offer: for the default agent, and for each agent.
struct SubaShortcuts: AppShortcutsProvider {
    /// Only when the agents have changed since the last time, launches included: iOS has a quota, and past it refuses new names
    /// (« Failed to refresh AppShortcut parameters », code 5).
    @MainActor static func refresh(_ agents: [Agent]) {
        let key = "shortcutAgents", names = agents.map { "\($0.id) \($0.name)" }
        guard !names.isEmpty, names != UserDefaults.standard.stringArray(forKey: key) else { return }
        UserDefaults.standard.set(names, forKey: key)
        updateAppShortcutParameters()
    }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NewConversationIntent(),
            phrases: ["Nouvelle discussion avec \(.applicationName)", "Nouvelle discussion avec \(\.$agent) dans \(.applicationName)"],
            shortTitle: "Nouvelle discussion", systemImageName: "square.and.pencil")
        AppShortcut(
            intent: DictateIntent(), phrases: ["Dicter avec \(.applicationName)", "Dicter à \(\.$agent) avec \(.applicationName)"],
            shortTitle: "Dicter", systemImageName: "mic")
        AppShortcut(
            intent: SendPhotoIntent(),
            phrases: ["Envoyer une photo avec \(.applicationName)", "Envoyer une photo à \(\.$agent) avec \(.applicationName)"],
            shortTitle: "Envoyer une photo", systemImageName: "photo")
    }
}
