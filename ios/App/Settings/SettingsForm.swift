import SubaCore
import SubaUI
import SwiftUI

/// A page of settings, with the cards of the mockup.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(Client.self) private var client

    var body: some View {
        Form { Group { content }.listRowBackground(Palette.card) }
            .foregroundStyle(Palette.text, Palette.muted)  // the grey of iOS is too light on white: 3.4 to 1
            .scrollContentBackground(.hidden)
            .background { Palette.background.ignoresSafeArea() }  // behind the keyboard too
            .switches()
            .offlineBanner(client)
    }
}
