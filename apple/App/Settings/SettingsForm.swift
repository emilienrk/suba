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

extension View {
    /// Asks where a file goes. `onDone`: the app has no more use for it.
    func handsOver(_ file: Binding<URL?>, onDone: @escaping () -> Void) -> some View {
        sheet(isPresented: Binding { file.wrappedValue != nil } set: { if !$0 { file.wrappedValue = nil } }, onDismiss: onDone) {
            if let url = file.wrappedValue { ShareSheet(urls: [url]) }
        }
    }
}
