import SubaCore
import SubaUI
import SwiftUI

/// Around the avatar of the agent: how full its context is.
struct ContextRing: View {
    let share: Double

    private var color: Color { share >= 0.95 ? .red : share >= 0.8 ? .orange : Palette.link }

    var body: some View {
        ZStack {
            Circle().stroke(Palette.line, lineWidth: 2.5)
            Circle().trim(from: 0, to: share).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .padding(1.25)
    }
}

struct ContextRow: View {
    let context: Conversation.Context

    var body: some View {
        LabeledContent {
            if let share = context.share { Text(share, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
        } label: {
            Text("Contexte")
            Text(words).foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("context")
    }

    private var words: LocalizedStringKey {
        let tokens = context.tokens.formatted()
        guard let limit = context.limit?.formatted() else { return context.estimated ? "environ \(tokens) jetons" : "\(tokens) jetons" }
        return context.estimated ? "environ \(tokens) sur \(limit)" : "\(tokens) sur \(limit)"
    }
}
