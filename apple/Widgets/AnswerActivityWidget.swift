import ActivityKit
import SubaCore
import SubaUI
import SwiftUI
import WidgetKit

/// The work of an agent, on the lock screen and in the Dynamic Island.
struct AnswerActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AnswerActivity.self) { context in
            AnswerActivityView(shown: Shown(context.attributes, context.state, isStale: context.isStale))
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .activityBackgroundTint(Palette.card)
                .activitySystemActionForegroundColor(Palette.text)
                .widgetURL(context.attributes.link)
        } dynamicIsland: { context in
            let shown = Shown(context.attributes, context.state, isStale: context.isStale)
            // A question only fits when its first line goes on both sides of the camera.
            let isAsking = shown.state.question?.text != nil
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if isAsking {
                        HStack(spacing: 6) {
                            ActivityAvatar(shown: shown, size: 30)
                            Text(shown.headline).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxHeight: .infinity)
                        .environment(\.colorScheme, .dark)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if isAsking { ActivityButton(shown: shown).frame(maxHeight: .infinity).environment(\.colorScheme, .dark) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    AnswerActivityView(shown: shown, hasHeader: !isAsking, saidLines: 2)
                        .padding([.horizontal, .bottom], 6)
                        .environment(\.colorScheme, .dark)
                }
            } compactLeading: {
                ActivityAvatar(shown: shown, size: 24)
            } compactTrailing: {
                Group {
                    if shown.state.question != nil {
                        Image(systemName: "questionmark.bubble.fill").foregroundStyle(Palette.link)
                    } else if let start = shown.state.start {
                        // The text of a timer takes all the room that it is given.
                        Text(timerInterval: start...start.addingTimeInterval(8 * 3_600), countsDown: false)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 44)
                    }
                }
                .font(.footnote.weight(.semibold))
                .environment(\.colorScheme, .dark)
            } minimal: {
                ActivityAvatar(shown: shown, size: 24)
            }
            .widgetURL(context.attributes.link)
        }
    }
}

extension AnswerActivity {
    var link: URL? { URL(string: "suba://conversation/\(conversation)") }
}

/// What there is to say, once what is hidden is left out.
private struct Shown {
    let conversation: String
    let state: AnswerState
    let isStale: Bool
    /// Empty when the content is hidden.
    let title: String
    let agent: String
    let avatar: Agent.Avatar?

    init(_ attributes: AnswerActivity, _ state: AnswerState, isStale: Bool) {
        (conversation, self.state, self.isStale) = (attributes.conversation, state, isStale)
        // It may have been locked since the activity began.
        (title, agent, avatar) = state.hidden ? ("", "", nil) : (attributes.title, attributes.agent, attributes.avatar)
    }

    var isStopped: Bool { state.status == .stopped }

    var headline: String {
        if !title.isEmpty { return state.question == nil ? title : agent }
        if isStopped { return String(localized: "Arrêté") }
        return state.question == nil ? String(localized: "Un agent travaille") : String(localized: "Un agent a une question")
    }

    var details: Text {
        if state.question != nil { return Text(title) }
        if isStopped { return title.isEmpty ? Text("Travail gardé") : Text("Arrêté, travail gardé") }
        var parts = [agent].filter { !$0.isEmpty }.map { Text($0) }
        if isStale {
            parts.append(Text("Sans nouvelles, ouvre l’app"))
        } else {
            if let start = state.start { parts.append(Text(timerInterval: start...start.addingTimeInterval(8 * 3_600), countsDown: false)) }
            if state.actions > 0 { parts.append(state.actions == 1 ? Text("1 action") : Text("\(state.actions) actions")) }
        }
        return parts.dropFirst().reduce(parts.first ?? Text(verbatim: "")) { Text("\($0) · \($1)") }
    }
}

/// The same in the expanded Dynamic Island and on the lock screen, which leaves 160 points at most.
private struct AnswerActivityView: View {
    let shown: Shown
    var hasHeader = true
    /// A third line would be cut by the round corners of the Dynamic Island.
    var saidLines = 3

    var body: some View {
        VStack(alignment: .leading, spacing: hasHeader ? 10 : 8) {
            if hasHeader {
                HStack(spacing: 12) {
                    ActivityAvatar(shown: shown, size: 42)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shown.headline).font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                        shown.details.font(.footnote).monospacedDigit().foregroundStyle(Palette.muted)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ActivityButton(shown: shown)
                }
            }
            if let question = shown.state.question, let text = question.text {
                Text(text).font(.subheadline).foregroundStyle(Palette.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let options = question.options, !options.isEmpty { choices(options, question.block) }
            } else if let said = shown.state.said, !said.isEmpty {
                Text(said).font(.subheadline).foregroundStyle(Palette.text).lineLimit(saidLines).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choices(_ options: [String], _ block: String) -> some View {
        HStack(spacing: 8) {
            ForEach(options.indices, id: \.self) { place in
                Button(intent: ChooseOptionIntent(option: place, block: block, conversation: shown.conversation, message: shown.state.message)) {
                    Text(options[place]).frame(maxWidth: .infinity).modifier(Pill(color: place == 0 ? Palette.accent : Palette.field, isAccent: place == 0, height: hasHeader ? 38 : 34))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// « Arrêter », « Reprendre » or « Répondre ».
private struct ActivityButton: View {
    let shown: Shown

    var body: some View {
        let state = shown.state
        if state.question != nil {
            if let link = URL(string: "suba://conversation/\(shown.conversation)") {
                Link(destination: link) { Text("Répondre").modifier(Pill(color: Palette.field)) }
            }
        } else if shown.isStopped {
            Button(intent: ResumeAnswerIntent(conversation: shown.conversation, message: state.message)) {
                Text("Reprendre").modifier(Pill(color: Palette.field))
            }
            .buttonStyle(.plain)
        } else {
            Button(intent: StopAnswerIntent(conversation: shown.conversation, message: state.message)) {
                Text(state.isStopping == true ? "Arrêt…" : "Arrêter").modifier(Pill(color: Palette.field))
            }
            .buttonStyle(.plain)
            .disabled(state.isStopping == true)
        }
    }
}

private struct Pill: ViewModifier {
    let color: Color
    var isAccent = false
    var height: CGFloat = 38

    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(isAccent ? .white : Palette.text)
            .padding(.horizontal, 14)
            .frame(height: height)
            .background(color, in: .capsule)
            .contentShape(.capsule)
    }
}

private struct ActivityAvatar: View {
    let shown: Shown
    let size: CGFloat

    var body: some View {
        if shown.title.isEmpty {
            AvatarView(symbol: "sparkle", color: Color(hex: "#5b636d")!, size: size)
        } else {
            AvatarView(shown.avatar, size: size)
        }
    }
}
