import SubaCore
import SubaUI
import SwiftUI

/// « Assistant t'écoute »: what the Action button dictates, while the app is on the screen.
struct ListeningScreen: View {
    private let message = SpokenMessage.shared
    private let dictation = Voice.shared.dictation  // for its download
    @State private var heights = Array(repeating: 0.0, count: 24)
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            AvatarView(message.agent?.avatar, size: 92)
            Text(title).font(.title2.weight(.bold)).padding(.top, 18).accessibilityIdentifier("listening")
            details.font(.subheadline).foregroundStyle(Palette.muted).padding(.top, 4)
            ScrollView {
                Text(message.isVoice ? Self.time(message.seconds) : message.draft?.text ?? "").monospacedDigit().font(.title.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, 24)
            if message.state == .listening {
                wave
                Text("Appuie encore pour envoyer").font(.subheadline).foregroundStyle(Palette.muted).padding(.top, 14)
            }
            buttons.padding(.top, 22)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 30)
        .padding(.top, 48)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .onChange(of: message.height) { heights = heights.dropFirst() + [message.height] }
    }

    private static func time(_ seconds: Double) -> String { Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)) }

    private var title: LocalizedStringKey {
        switch message.state {
        case .waiting: "Envoyer ce message ?"
        case .sending: "Envoi…"
        case .failed: "Personne ne t’écoute"
        case .idle, .opening, .listening: "\(message.agent?.name ?? "Suba") t’écoute"
        }
    }

    @ViewBuilder private var details: some View {
        switch message.state {
        case .opening:
            if let download = dictation.download { ProgressView(download).padding(.horizontal, 30) } else { Text("Un instant…") }
        case .waiting: Text("Je n’écoute plus. Rien n’est encore parti.")
        case .failed(.notAllowed): Text("Suba n’a pas le droit d’utiliser le micro.")
        case .failed(.busy): Text("Le micro est déjà pris.")
        case .failed(.other): Text("Le micro n’a pas démarré.")
        case .listening where message.isVoice: Text("Cet iPhone ne sait pas écrire cette langue : ce sera un vocal.")
        case .idle, .listening, .sending: Text("Dans une nouvelle discussion")
        }
    }

    private var wave: some View {
        HStack(spacing: 5) {
            ForEach(heights.indices, id: \.self) { place in
                Capsule().fill(Palette.link).frame(width: 5, height: 5 + 51 * heights[place])
            }
        }
        .frame(height: 56)
        .animation(.linear(duration: 0.1), value: heights)
        .accessibilityHidden(true)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            if case .failed(let failure) = message.state {
                button("Fermer") { await message.cancel() }.buttonStyle(.glass)
                if failure == .notAllowed, let settings = URL(string: UIApplication.openSettingsURLString) {
                    button("Ouvrir les réglages") { openURL(settings) }.buttonStyle(.glassProminent).foregroundStyle(.white)
                }
            } else {
                button("Annuler") { await message.cancel() }.buttonStyle(.glass)
                button("Envoyer") { await message.send() }.buttonStyle(.glassProminent).foregroundStyle(.white)
            }
        }
        .tint(Palette.accent)
        .disabled(message.state == .sending)
    }

    private func button(_ title: LocalizedStringKey, _ action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
        }
    }

    // MARK: Its window

    private static var window: UIWindow?

    /// Over everything, sheets included: the Action button does not wait until they are closed.
    static func show(_ isShown: Bool) {
        if isShown, window == nil, let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first {
            scene.keyWindow?.endEditing(true)
            let new = UIWindow(windowScene: scene)
            new.windowLevel = .normal + 1
            new.overrideUserInterfaceStyle = scene.keyWindow?.overrideUserInterfaceStyle ?? .unspecified
            new.rootViewController = UIHostingController(rootView: ListeningScreen())
            new.isHidden = false
            window = new
        } else if !isShown, let old = window {
            window = nil
            UIView.animate(withDuration: 0.25) { old.alpha = 0 } completion: { _ in old.isHidden = true }
        }
    }
}
