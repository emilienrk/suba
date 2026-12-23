import SubaCore
import SubaUI
import SwiftUI

/// The ghost of the mockup, drawn on a square of 24.
struct Ghost: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 5, y: 20))
        path.addLine(to: CGPoint(x: 5, y: 11))
        path.addArc(center: CGPoint(x: 12, y: 11), radius: 7, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: 19, y: 20))
        for (x, y) in [(16.7, 18.2), (14.3, 20), (12, 18.2), (9.7, 20), (7.3, 18.2)] { path.addLine(to: CGPoint(x: x, y: y)) }
        path.closeSubpath()
        for x in [9.5, 14.5] {
            path.move(to: CGPoint(x: x, y: 10.5))
            path.addLine(to: CGPoint(x: x, y: 11.5))
        }
        let side = min(rect.width, rect.height)
        return path.applying(CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: side / 24, y: side / 24))
    }

    func drawn(_ size: CGFloat, width: CGFloat) -> some View {
        stroke(style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// In the place of the agent's.
struct IncognitoAvatar: View {
    var body: some View {
        Ghost().drawn(20, width: 1.8)
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Color(hex: "#4b5563")!, in: .circle)
    }
}

/// Before the first message.
struct IncognitoWelcome: View {
    var body: some View {
        VStack(spacing: 12) {
            Ghost().drawn(52, width: 2.8)
            Text("Rien n’est gardé").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Pas d’historique, pas de mémoire. L’agent peut lire et chercher sur le web, mais il ne modifie rien.")
                .font(.callout)
                .foregroundStyle(Palette.muted)
        }
        .foregroundStyle(Palette.text)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.bottom, 150)  // the bars above the field
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("incognito-welcome")
    }
}

/// Above the field.
struct IncognitoBar: View {
    let model: ChatModel

    var body: some View {
        HStack(spacing: 10) {
            Text("Effacée quand tu quittes").frame(maxWidth: .infinity, alignment: .leading)
            Button { model.keep() } label: {
                Text("Garder")
                    .fontWeight(.semibold)
                    .foregroundStyle(Palette.incognito)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Palette.text, in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(!model.canKeep)
            .opacity(model.canKeep ? 1 : 0.4)
            .accessibilityIdentifier("keep")
        }
        .font(.subheadline)
        .foregroundStyle(Palette.text)
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 8))
        .background(Palette.incognito, in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.muted, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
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
