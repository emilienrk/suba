import SubaCore
import SubaUI
import SwiftUI

/// Who the agent is, at the top of its page.
struct AgentHeader: View {
    @Binding var draft: AgentDraft
    @State private var isChoosing = false

    var body: some View {
        VStack(spacing: 12) {
            Button { isChoosing = true } label: {
                AvatarView(symbol: draft.symbol, color: Color(hex: draft.color) ?? Palette.accent, size: 84)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.text)
                            .frame(width: 30, height: 30)
                            .background(Palette.field, in: .circle)
                            .overlay { Circle().stroke(Palette.background, lineWidth: 3) }
                    }
            }
            .accessibilityLabel("Changer l’avatar")
            TextField("Nom", text: $draft.name).font(.title.bold()).minimumScaleFactor(0.5).multilineTextAlignment(.center).accessibilityIdentifier("name")
            TextField("À quoi il sert", text: $draft.description, axis: .vertical)
                .foregroundStyle(Palette.muted).multilineTextAlignment(.center).accessibilityIdentifier("description")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $isChoosing) { AvatarSheet(draft: $draft) }
    }
}

private struct AvatarSheet: View {
    @Binding var draft: AgentDraft
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var cell = 48

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    AvatarView(symbol: draft.symbol, color: Color(hex: draft.color) ?? Palette.accent, size: 96)
                    AvatarChoices(draft: $draft, cell: cell)
                }
                .padding(20)
            }
            .foregroundStyle(Palette.text)
            .background(Palette.background)
            .navigationTitle("Avatar")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
    }
}

struct InstructionsField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    /// It may have hundreds of lines.
    var isLong = false

    var body: some View { TextField(prompt, text: $text, axis: .vertical).lineLimit(3...(isLong ? 12 : 16)) }
}
