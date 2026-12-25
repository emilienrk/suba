import SubaCore
import SubaUI
import SwiftUI

/// « 6 actions en 42 s », which unfolds.
struct WorkView: View {
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { model.toggleWork(row) } label: {
                HStack(spacing: 8) {
                    Image(systemName: row.message.isUnderWay ? "circle.dotted" : "checkmark.circle")
                    Text(summary)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).rotationEffect(.degrees(row.isExpanded ? 180 : 0))
                }
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                .frame(minHeight: Touch.size)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("work")
            .accessibilityValue(row.isExpanded ? "Déplié" : "Replié")
            if row.isExpanded { steps }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        let actions = String(AttributedString(localized: "^[\(row.actionCount) action](inflect: true)").characters)
        guard !row.message.isUnderWay, let duration = row.message.duration else { return actions }
        return String(localized: "\(actions) en \(WorkView.text(duration))")
    }

    /// « 42 s », « 3 min », « 1 h 05 ».
    static func text(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        return switch seconds {
        case ..<60: "\(max(seconds, 1)) s"
        case ..<3_600: "\(seconds / 60) min"
        default: "\(seconds / 3_600) h \(String(format: "%02d", seconds % 3_600 / 60))"
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let steps = row.steps {
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: step.symbol).frame(width: 18).accessibilityHidden(true)
                        if step.kind == .text {
                            Text(step.words).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(step.label).font(.footnote.monospaced()).lineLimit(2)
                        }
                    }
                    .foregroundStyle(step.ok == false ? Palette.danger : Palette.muted)
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(step.ok == false ? Text("Échec") : Text(verbatim: ""))
                }
            } else {
                Text(model.client.isOffline ? "Le détail se lit avec une connexion." : "Chargement…").foregroundStyle(Palette.muted)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .padding(.bottom, 14)
        .accessibilityIdentifier("steps")
    }
}

extension Step {
    /// The whole of what the agent said, on its lines, without the marks of the bold and of the code.
    fileprivate var words: AttributedString {
        let text = detail.isEmpty ? label : detail
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    var symbol: String {
        switch kind {
        case .text: "text.quote"
        case .shell: "terminal"
        case .read: "doc.text"
        case .edit: "pencil"
        case .web: "globe"
        case .agent: "person"
        case .skill: "sparkles"
        case .tool, .unknown: "wrench.and.screwdriver"
        }
    }
}
