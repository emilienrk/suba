import SubaUI
import SwiftUI

/// The bar of the mockup. In A1, + starts the trials: attachments, voice and the choice of the model come later.
struct ComposerView: View {
    let conversation: TrialConversation
    /// The bar grows with the text, and the list has to make room.
    let onResize: (CGFloat) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    ForEach(TrialConversation.Trial.allCases, id: \.self) { trial in
                        Button(trial.title) { conversation.start(trial) }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Essais")

                TextField("Message", text: $text, prompt: Text("Message").foregroundStyle(Palette.muted), axis: .vertical)
                    .lineLimit(1...6)
                    .focused($isFocused)
                    .font(.body)
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .onTapGesture { isFocused = true }
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                    .accessibilityIdentifier("field")

                Button {
                    conversation.send(text)
                    text = ""
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white.opacity(isEmpty ? 0.6 : 1))
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .glassEffect(.regular.tint(Palette.accent).interactive(), in: .circle)
                .disabled(isEmpty)
                .accessibilityLabel("Envoyer")
                .accessibilityIdentifier("send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: \.size.height, action: onResize)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }
}
