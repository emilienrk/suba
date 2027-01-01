import SubaCore
import SubaUI
import SwiftUI

/// A page of the settings. Each one has its file in this folder.
enum SettingsPage: Hashable {
    case agent(String), newAgent
    case application, models, modelsOf(String), notifications, permissions, usage, usageHistory, providers(String), secrets, memory, memoryHistory, tidying, devices, server
    case secret(String, SecretKind = .variable)
    case tools, tool(Tool)

    /// `suba://settings/<name>`.
    init?(link: String) {
        let pages: [String: SettingsPage] = [
            "application": .application, "models": .models, "notifications": .notifications, "permissions": .permissions, "usage": .usage, "usage-history": .usageHistory, "secrets": .secrets, "tools": .tools,
            "memory": .memory, "memory-history": .memoryHistory, "tidying": .tidying, "devices": .devices, "server": .server,
        ]
        guard let page = pages[link] else { return nil }
        self = page
    }
}

extension View {
    /// The green of the mockup: the blue of the buttons is too close to white in the dark theme.
    func switches() -> some View { toggleStyle(SwitchToggleStyle(tint: Color(hex: "#1f8a4c") ?? Palette.accent)) }
}
