import SubaCore
import SubaUI
import SwiftUI

/// The avatar at the top of a conversation. Around it, how full the context is.
struct DetailsButton: View {
    let model: ChatModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var share: Double? { model.conversation?.context?.share }

    var body: some View {
        Button {
            closeKeyboard()
            model.isDetailed = true
        } label: {
            Group { if model.isIncognito, !model.isNew { IncognitoAvatar() } else { AvatarView(model.agent?.avatar, size: 36) } }
                .frame(width: Touch.size, height: Touch.size)
                .overlay { if let share { ContextRing(share: share).animation(reduceMotion ? nil : .smooth, value: share) } }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Détails")
        .accessibilityValue(share.map { Text("Contexte rempli à \($0.formatted(.percent.precision(.fractionLength(0))))") } ?? Text(""))
        .accessibilityIdentifier("details")
    }
}
