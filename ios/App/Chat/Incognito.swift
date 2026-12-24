import SubaCore
import SubaUI
import SwiftUI

/// In the place of the agent's.
struct IncognitoAvatar: View {
    var body: some View {
        Icon.ghost.sized(22)
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Color(hex: "#4b5563")!, in: .circle)
    }
}

/// Before the first message.
struct IncognitoWelcome: View {
    var body: some View {
        VStack(spacing: 12) {
            Icon.ghost.sized(56)
            Text("Rien n’est gardé").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        }
        .foregroundStyle(Palette.text)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.bottom, 150)  // the bars above the field
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("incognito-welcome")
    }
}

/// Beside the avatar, until the first message.
struct IncognitoToggle: View {
    let model: ChatModel
    let turn: () -> Void

    var body: some View {
        Button(action: turn) {
            Icon.ghost.sized(24)
                .foregroundStyle(model.isIncognito ? Palette.incognito : Palette.text)
                .frame(width: 36, height: 36)
                .background(model.isIncognito ? Palette.text : .clear, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!model.canTurn)
        .accessibilityLabel("Discussion privée")
        .accessibilityAddTraits(model.isIncognito ? .isSelected : [])
        .accessibilityIdentifier("incognito")
    }
}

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
                if phase == .background { UIApplication.shared.closeKeyboard() }  // its suggestions are words of the field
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
