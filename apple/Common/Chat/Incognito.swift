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
                .frame(width: Touch.size, height: Touch.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!model.canTurn)
        .accessibilityLabel("Discussion privée")
        .accessibilityAddTraits(model.isIncognito ? .isSelected : [])
        .accessibilityIdentifier("incognito")
    }
}
