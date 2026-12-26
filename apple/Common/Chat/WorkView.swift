import SubaCore
import SubaUI
import SwiftUI

/// « 6 actions en 42 s », which unfolds. With what the agent said between them, when the user wants to see it.
struct WorkView: View {
    let row: MessageRow
    let model: ChatModel
    @AppStorage(Preferences.asides) private var showsAsides = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsAsides || row.saysAll, row.hasAsides {
                ForEach(row.parts) { part in
                    switch part {
                    case .actions(let steps):
                        FoldedSteps(steps: steps, summary: summary(of: steps), isUnderWay: row.message.isUnderWay && steps.last?.ok == nil,
                                    isExpanded: row.expanded.contains(part.id), empty: "") {
                            row.isTouched = true
                            row.expanded.formSymmetricDifference([part.id])
                        }
                    case .said(_, let blocks): SaidView(blocks, margin: MessageRowView.margin)
                    }
                }
            } else {
                FoldedSteps(steps: row.steps, summary: summary, isUnderWay: row.message.isUnderWay, isExpanded: row.isExpanded,
                            empty: model.client.isOffline ? "Le détail se lit avec une connexion." : "Chargement…") { model.toggleWork(row) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: (showsAsides || row.saysAll) && model.client.isConnected) { if showsAsides || row.saysAll { await model.loadSteps(row) } }
    }

    private var summary: String {
        let actions = Self.actions(row.actionCount)
        guard !row.message.isUnderWay, let duration = row.message.duration else { return actions }
        return String(localized: "\(actions) en \(Self.text(duration))")
    }

    private func summary(of steps: [Step]) -> String {
        let actions = Self.actions(steps.count)
        guard let start = steps.first?.startedAt, let end = steps.last?.endedAt else { return actions }
        return String(localized: "\(actions) en \(Self.text(end.timeIntervalSince(start)))")
    }

    private static func actions(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) action](inflect: true)").characters)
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
}

private struct FoldedSteps: View {
    /// Null: they have not come yet, and `empty` says why.
    let steps: [Step]?
    let summary: String
    let isUnderWay: Bool
    let isExpanded: Bool
    let empty: LocalizedStringKey
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: isUnderWay ? "circle.dotted" : "checkmark.circle")
                    Text(summary)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                .frame(minHeight: Touch.size)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("work")
            .accessibilityValue(isExpanded ? "Déplié" : "Replié")
            if isExpanded { list }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let steps {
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
                Text(empty).foregroundStyle(Palette.muted)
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

extension String {
    /// With its bold and its code, and its lines as they are.
    var lightMarkdown: AttributedString {
        (try? AttributedString(markdown: self, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(self)
    }
}

extension Step {
    /// The whole of what the agent said, on its lines, without the marks of the bold and of the code.
    fileprivate var words: AttributedString { (detail.isEmpty ? label : detail).lightMarkdown }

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
