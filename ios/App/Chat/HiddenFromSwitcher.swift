import SubaUI
import SwiftUI

extension View {
    /// iOS keeps a picture of the app on the disk, for the app switcher.
    func hiddenFromSwitcher() -> some View { modifier(HiddenFromSwitcher()) }
}

private struct HiddenFromSwitcher: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @State private var cover = Cover()

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) {
                cover.isShown = phase != .active
                if phase == .background { closeKeyboard() }  // its suggestions are words of the field
            }
            .onDisappear { cover.isShown = false }
    }

    /// A window: a file, or a sheet, may be above the conversation.
    @MainActor private final class Cover {
        private var window: UIWindow?

        var isShown = false {
            didSet {
                guard isShown != oldValue else { return }
                window?.isHidden = true
                window = nil
                guard isShown, let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { return }
                let window = UIWindow(windowScene: scene)
                window.windowLevel = .alert + 1
                window.rootViewController = UIHostingController(rootView: Palette.incognito.ignoresSafeArea())
                window.isHidden = false
                self.window = window
            }
        }
    }
}
