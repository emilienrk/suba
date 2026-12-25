import SubaCore
import SubaUI
import SwiftUI

/// A page of settings, with the cards of macOS.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(Client.self) private var client

    var body: some View {
        Form { content }.formStyle(.grouped).switches().offlineBanner(client)
    }
}
