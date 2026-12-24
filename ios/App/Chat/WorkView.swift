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
                .frame(minHeight: 44)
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
                        Text(step.label)
                            .font(step.kind == .text ? .footnote : .footnote.monospaced())
                            .lineLimit(step.kind == .text ? 4 : 2)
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

/// Above the field while an agent works: « ls projects · 12 s ».
struct ActivityLine: View {
    let row: MessageRow
    let model: ChatModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            // Beside the largest « Arrêter », nothing else would fit.
            work.dynamicTypeSize(...DynamicTypeSize.accessibility1)
            Button("Arrêter", action: model.stop)
                .fontWeight(.semibold)
                .foregroundStyle(Palette.danger)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .contentShape(.rect)
                .disabled(model.errand.isRunning || model.client.isOffline)
                .accessibilityIdentifier("stop")
        }
        .font(.footnote)
        .padding(.horizontal, 8)
        .padding(.vertical, -8)
    }

    private var work: some View {
        HStack(spacing: 8) {
            Circle().fill(row.message.status == .queued ? Palette.muted : Palette.live).frame(width: 8, height: 8)
            Text(label).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            if let start = row.message.startedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(verbatim: "· \(WorkView.text(max(0, context.date.timeIntervalSince(start))))").monospacedDigit()
                }
                .layoutPriority(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.muted)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("activity")
    }

    private var label: String {
        if row.message.status == .queued { return String(localized: "En attente") }
        return row.steps?.last { $0.kind != .text && $0.endedAt == nil }?.label ?? String(localized: "Répond en ce moment")
    }
}
