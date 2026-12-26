import SubaCore
import SubaUI
import SwiftUI

/// Above the field of their chief: what each sub-agent at work does, or that it waits for the user.
struct SubAgentBars: View {
    let model: ChatModel

    var body: some View {
        let agents = model.subAgents.filter { $0.isAtWork || $0.isAsking }
        if !agents.isEmpty {
            HStack(spacing: 0) {
                VStack(spacing: 0) { ForEach(agents) { SubAgentBar(agent: $0, model: model) } }
                // While the chief works too, the button beside the field stops them all.
                if model.working == nil, agents.contains(where: \.isAtWork) { stop }
            }
            .padding(.leading, 14)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        }
    }

    private var stop: some View {
        Button(action: model.stop) {
            Image(systemName: "stop.fill").font(.system(size: 13, weight: .semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.muted)
        .disabled(model.errand.isRunning || model.client.isOffline)
        .help("Arrêter les agents")
        .accessibilityLabel("Arrêter les agents")
        .accessibilityIdentifier("stop-agents")
    }
}

/// « Relecture sécurité · Codex · lit store.py »
private struct SubAgentBar: View {
    let agent: SubAgent
    let model: ChatModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // What it waits for must not be cut.
        let engine = Text(verbatim: agent.isAsking ? " · " : " · \(model.engine(of: agent)) · ").foregroundStyle(Palette.muted)
        let doing = Text(agent.doing(model.client.live.works[agent.answer?.id ?? ""])).foregroundStyle(agent.isAsking ? Palette.link : Palette.muted)
        Button { model.opened = agent.id } label: {
            HStack(spacing: 8) {
                Image(systemName: agent.isAsking ? "questionmark.circle.fill" : "circle.fill")
                    .font(.system(size: agent.isAsking ? 15 : 8))
                    .foregroundStyle(agent.isAsking ? Palette.link : Palette.live)
                    .symbolEffect(.pulse, isActive: !reduceMotion && !agent.isAsking)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text("\(Text(verbatim: agent.conversation.name).fontWeight(.semibold))\(engine)\(doing)")
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .foregroundStyle(Palette.text)
            .padding(.trailing, 14)
            .frame(minHeight: Touch.size)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sub-agent")
    }
}

/// Under the answer that started them, for good: « 2 agents », which lists them.
struct SubAgentsLine: View {
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        Menu {
            ForEach(model.subAgents.filter { $0.conversation.launchedBy == row.id }) { agent in
                Button { model.opened = agent.id } label: {
                    Text(verbatim: agent.conversation.name)
                    Text(verbatim: "\(model.engine(of: agent)) · \(agent.state)")
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.2")
                Text("^[\(row.agentCount) agent](inflect: true)")
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .font(.subheadline)
            .foregroundStyle(Palette.muted)
            .frame(minHeight: Touch.size)
            .contentShape(.rect)
        }
        .menuOrder(.fixed)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("agents")
    }
}

/// What the chief wrote to its sub-agent, under its name: these are not the user's words.
struct MissionView: View {
    @Bindable var row: MessageRow
    let model: ChatModel

    var body: some View {
        Button { row.isUnfolded.toggle() } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    AvatarView(model.agent?.avatar, size: 22)
                    Text(verbatim: model.agent?.name ?? "").font(.subheadline.weight(.semibold))
                }
                Text(row.message.text.lightMarkdown).lineLimit(row.isUnfolded ? nil : 6).multilineTextAlignment(.leading)
            }
            .font(.subheadline)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mission")
    }
}

extension ChatModel {
    fileprivate func engine(of agent: SubAgent) -> String {
        let engine = agent.conversation.backend ?? self.agent?.backend ?? ""
        return client.backends.first { $0.name == engine }?.label ?? Backend.name(engine)
    }
}

extension SubAgent {
    /// What it does now: « lit store.py ».
    fileprivate func doing(_ work: Live.Work?) -> String {
        if isAsking { return String(localized: "attend ta réponse") }
        guard answer?.status == .running else { return String(localized: "attend son tour") }
        if work?.text.isEmpty == false { return String(localized: "écrit") }
        guard let step = work?.steps.last, step.kind != .text else { return String(localized: "réfléchit") }
        let file = step.label.split(separator: "/").last.map(String.init) ?? step.label
        return switch step.kind {
        case .shell: String(localized: "lance \(step.label)")
        case .read: String(localized: "lit \(file)")
        case .edit: String(localized: "modifie \(file)")
        case .web: String(localized: "cherche \(step.label)")
        case .skill: String(localized: "suit \(step.label)")
        case .agent, .tool, .text, .unknown: String(localized: "utilise \(step.label)")
        }
    }

    /// Where it is, once and for all or for now.
    fileprivate var state: String {
        if isAsking { return String(localized: "Attend ta réponse") }
        if isAtWork { return String(localized: "Au travail") }
        return switch answer?.status {
        case .done: String(localized: "Terminé")
        case .failed: String(localized: "Échec")
        default: String(localized: "Arrêté")
        }
    }
}
