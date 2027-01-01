import SubaCore
import SubaUI
import SwiftUI

/// Who the agent is, at the top of its page.
struct AgentHeader: View {
    @Binding var draft: AgentDraft
    @State private var isChoosing = false
    @FocusState private var isNaming: Bool

    var body: some View {
        HStack(spacing: 16) {
            Button { isChoosing = true } label: {
                AvatarView(symbol: draft.symbol, color: Color(hex: draft.color) ?? Palette.accent, size: 64)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.text)
                            .frame(width: 22, height: 22)
                            .background(Palette.field, in: .circle)
                    }
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Changer l’avatar")
            .accessibilityLabel("Changer l’avatar")
            .popover(isPresented: $isChoosing, arrowEdge: .bottom) {
                VStack(spacing: 14) { AvatarChoices(draft: $draft, cell: 34) }.foregroundStyle(Palette.text).padding(16).frame(width: 370)
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Nom", text: $draft.name, prompt: Text("Nom").foregroundStyle(.placeholder)).font(.title2.bold()).focused($isNaming)
                TextField("À quoi il sert", text: $draft.description, prompt: Text("À quoi il sert").foregroundStyle(.placeholder), axis: .vertical).foregroundStyle(Palette.muted)
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.leading)
        }
        .padding(.vertical, 4)
        .onAppear { isNaming = draft.name.isEmpty }
    }
}

/// As tall as its text. Unlike in a `TextField`, the return key goes to the next line.
struct InstructionsField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    /// It may have hundreds of lines: they scroll in the field, or the settings under it would be out of reach.
    var isLong = false

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .scrollDisabled(!isLong)
            .padding(.horizontal, -5)  // that of its lines
            .frame(minHeight: 84, maxHeight: isLong ? 240 : nil, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .topLeading) { if text.isEmpty { Text(prompt).foregroundStyle(.placeholder).allowsHitTesting(false).accessibilityHidden(true) } }
            .accessibilityLabel(Text(prompt))
    }
}
