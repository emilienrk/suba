import SubaCore
import SwiftUI

/// A big card that is closed, in two lines: what it was about, and how it ended.
struct CardSummary {
    enum Mark { case done, none, problem }

    let title: String
    let outcome: String
    let mark: Mark

    /// Null for a card that is still open, or that is small enough to stay as it is.
    init?(_ block: Block, _ content: Block.Content, isWaiting: Bool) {
        guard !block.open else { return nil }
        let isAnswered = block.answer != nil
        let nothing = String(localized: "Sans réponse", bundle: .module), waiting = String(localized: "En attente d'envoi", bundle: .module)
        switch content {
        case .approval(let approval):
            let end = approval.outcome(block.state)
            (title, outcome) = (approval.heading(block.text), end.words)
            mark = end.isProblem ? .problem : block.answer == .approved ? .done : .none
        case .question(let question):
            let words: String? = switch block.answer {
            case .option(let index)? where question.options.indices.contains(index): question.options[index]
            case .text(let text)?: text
            default: nil
            }
            (title, outcome, mark) = (question.question, isWaiting ? waiting : words ?? nothing, isAnswered ? .done : .none)
        case .form(let form):
            title = form.title.isEmpty ? form.fields.first?.label ?? "" : form.title
            outcome = isWaiting ? waiting : isAnswered ? String(localized: "Envoyé", bundle: .module) : nothing
            mark = isAnswered ? .done : .none
        default: return nil
        }
    }
}

/// Unfolds the card, and folds it again.
struct FoldButton: View {
    let summary: CardSummary
    let isUnfolded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(summary.mark == .problem ? Palette.danger : Palette.muted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(summary.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(summary.outcome).font(.footnote).foregroundStyle(summary.mark == .problem ? Palette.danger : Palette.muted).lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.muted)
                    .rotationEffect(.degrees(isUnfolded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Touch.size, alignment: .leading)
            .background(Palette.card, in: .rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityValue(isUnfolded ? Text("Déplié", bundle: .module) : Text("Replié", bundle: .module))
        .accessibilityIdentifier("fold-card")
    }

    private var symbol: String {
        switch summary.mark {
        case .done: "checkmark.circle"
        case .none: "xmark.circle"
        case .problem: "exclamationmark.triangle"
        }
    }
}
