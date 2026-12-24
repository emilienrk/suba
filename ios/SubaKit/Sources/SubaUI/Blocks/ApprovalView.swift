import SubaCore
import SwiftUI

/// What an agent wants to do to Suba itself: all of it, in the words of the server, then two buttons. What is deleted for good is
/// red.
struct ApprovalView: View {
    let approval: Block.Approval
    let block: Block
    let isConnected: Bool
    let answer: (BlockAnswer) async throws -> Void
    @State private var working: BlockAnswer?
    @State private var hasFailed = false
    @ScaledMetric(relativeTo: .callout) private var tile: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(approval.heading(block.text)).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if !approval.consequence.isEmpty { Text(approval.consequence).font(.subheadline).foregroundStyle(Palette.muted) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !approval.conversations.isEmpty { conversations }
            if !approval.lines.isEmpty { changes }
            if !approval.why.isEmpty {
                Text("Selon l’agent : «\u{A0}\(approval.why)\u{A0}»", bundle: .module)
                    .font(.subheadline).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if block.open { choices } else { outcome }
        }
        .card()
        .sensoryFeedback(.error, trigger: hasFailed) { $1 }
    }

    @ViewBuilder private var icon: some View {
        let side = min(tile, 64)
        if let avatar = approval.avatar {
            AvatarView(avatar, size: side)
        } else {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(approval.deletes ? Palette.background : Palette.text)
                .frame(width: side, height: side)
                .background(approval.deletes ? Palette.danger : Palette.field, in: .rect(cornerRadius: 13))
                .accessibilityHidden(true)
        }
    }

    private var symbol: String {
        switch approval.action {
        case _ where approval.deletes: "trash"
        case .write, .open: "paperplane"
        case .stop: "stop.fill"
        case .resume: "arrow.clockwise"
        case .changeMemory, .undoMemory: "brain"
        case .addServer: "wrench.and.screwdriver"
        case .update: "arrow.down.circle"
        default: "slider.horizontal.3"
        }
    }

    // MARK: What would be done

    private var conversations: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(approval.conversations) { one in
                VStack(alignment: .leading, spacing: 1) {
                    Text(one.words).font(.subheadline)
                    Text(one.size).font(.footnote).foregroundStyle(Palette.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(approval.lines.indices, id: \.self) { index in
                let line = approval.lines[index]
                words(line)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(spoken(line))
            }
        }
    }

    /// « Modèle  ~~Opus~~  Sonnet ». A text has its own lines.
    private func words(_ line: Block.Approval.Line) -> Text {
        let gap = Text(verbatim: line.isText ? "\n" : "  ")
        let label = Text(line.label).foregroundStyle(Palette.muted)
        let comma = line.isText ? "\n" : ", "
        let parts = (line.label.isEmpty ? [] : [label])
            + (line.removed.isEmpty ? [] : [Text(line.removed.joined(separator: comma)).strikethrough().foregroundStyle(Palette.muted)])
            + (line.added.isEmpty ? [] : [Text(line.added.joined(separator: comma))])
        return parts.dropFirst().reduce(parts.first ?? Text(verbatim: "")) { Text("\($0)\(gap)\($1)") }
    }

    private func spoken(_ line: Block.Approval.Line) -> Text {
        let removed = line.removed.joined(separator: ", "), added = line.added.joined(separator: ", ")
        return switch (removed.isEmpty, added.isEmpty) {
        case (true, _): Text(verbatim: "\(line.label) \(added)")
        case (false, true): Text("\(line.label) Retiré : \(removed)", bundle: .module)
        case (false, false): Text("\(line.label) \(added), au lieu de \(removed)", bundle: .module)
        }
    }

    // MARK: What the user decides

    private var choices: some View {
        ButtonsLayout {
            Button { choose(.refused) } label: { WorkingLabel(texts: [Text("Non", bundle: .module)], isWorking: working == .refused) }
                .buttonStyle(BlockButtonStyle())
                .accessibilityIdentifier("refuse")
            Button { choose(.approved) } label: {
                WorkingLabel(texts: [Text(approval.verb), Text("Réessayer", bundle: .module), Text("Il faut une connexion", bundle: .module)],
                             shown: !isConnected ? 2 : hasFailed ? 1 : 0, isWorking: working == .approved)
            }
                // `danger` is light on the dark theme, where white could not be read on it.
                .buttonStyle(approval.deletes ? BlockButtonStyle(fill: Palette.danger, ink: Palette.background) : .main)
                .layoutValue(key: ButtonsLayout.Share.self, value: 2)
                .accessibilityIdentifier("approve")
        }
        .disabled(!isConnected)
        .allowsHitTesting(working == nil)
    }

    private var outcome: some View {
        let outcome = approval.outcome(block.state)
        return Text(outcome.words)
            .font(.subheadline)
            .foregroundStyle(outcome.isProblem ? Palette.danger : Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func choose(_ choice: BlockAnswer) {
        (working, hasFailed) = (choice, false)
        Task {
            do { try await answer(choice) } catch { (working, hasFailed) = (nil, true) }
        }
    }
}
