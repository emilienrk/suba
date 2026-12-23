import SubaCore
import SubaUI
import SwiftUI

/// The bar of the mockup. What comes later has its place here: the + (A5) at the left of the field, and the microphone (A7) in
/// place of the arrow when the field is empty.
struct ComposerView: View {
    let model: ChatModel
    /// The bar grows with the text, and the list has to make room.
    let onResize: (CGFloat) -> Void
    @State private var isFull = false
    @FocusState private var isFocused: Bool

    private var isEmpty: Bool { model.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let row = model.working { ActivityLine(row: row, model: model) }
            EngineMenu(model: model)
            field
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: \.size.height, action: onResize)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .alert("Il n’y a plus de place sur ton iPhone", isPresented: $isFull) {} message: {
            Text("Ton message est resté dans le champ. Libère de la place, puis envoie-le à nouveau.")
        }
    }

    private var field: some View {
        @Bindable var draft = model.draft
        return GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message", text: $draft.text, prompt: Text("Message").foregroundStyle(Palette.muted), axis: .vertical)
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
                    if model.send(draft.text) { draft.text = "" } else { isFull = true }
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
    }
}
