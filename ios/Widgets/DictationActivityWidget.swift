import ActivityKit
import AppIntents
import SubaUI
import SwiftUI
import WidgetKit

/// What the Action button dictates, on the lock screen and in the Dynamic Island. Touching it opens the app, on the same words.
struct DictationActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            DictationActivityView(shown: Shown(context))
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .activityBackgroundTint(Palette.card)
                .activitySystemActionForegroundColor(Palette.text)
        } dynamicIsland: { context in
            let shown = Shown(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { DictationActivityView(shown: shown).padding([.horizontal, .bottom], 6).environment(\.colorScheme, .dark) }
            } compactLeading: {
                AvatarView(shown.attributes.avatar, size: 24)
            } compactTrailing: {
                Group {
                    if shown.phase == .listening {
                        shown.timer.multilineTextAlignment(.trailing).frame(width: 40)
                    } else {
                        Image(systemName: shown.symbol)
                    }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.link)
                .environment(\.colorScheme, .dark)
            } minimal: {
                Image(systemName: shown.symbol).foregroundStyle(Palette.link).environment(\.colorScheme, .dark)
            }
        }
    }
}

private struct Shown {
    let attributes: DictationActivity
    let phase: DictationActivity.ContentState.Phase
    let text: String

    init(_ context: ActivityViewContext<DictationActivity>) {
        (attributes, text) = (context.attributes, context.state.text)
        // The app died while it listened: what was said is kept, and the buttons start it again.
        phase = context.isStale && context.state.phase == .listening ? .waiting : context.state.phase
    }

    var title: LocalizedStringKey {
        switch phase {
        case .listening: "\(attributes.agent) t’écoute"
        case .waiting: "Envoyer ce message ?"
        case .sending: "Envoi…"
        case .sent: "Envoyé"
        case .silent: "Je n’ai rien entendu"
        }
    }

    var symbol: String {
        switch phase {
        case .listening: "mic.fill"
        case .waiting: "questionmark.bubble.fill"
        case .sending: "arrow.up"
        case .sent: "checkmark"
        case .silent: "mic.slash.fill"
        }
    }

    /// The text of a timer takes all the room that it is given.
    var timer: some View {
        Text(timerInterval: attributes.startedAt...attributes.startedAt.addingTimeInterval(300), countsDown: false).monospacedDigit()
    }
}

/// The same in the expanded Dynamic Island and on the lock screen, which leaves 160 points at most.
private struct DictationActivityView: View {
    let shown: Shown

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AvatarView(shown.attributes.avatar, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(shown.title).font(.callout.weight(.semibold)).foregroundStyle(Palette.text).minimumScaleFactor(0.8)
                    Group {
                        if shown.phase == .listening { shown.timer } else { Text("Nouvelle discussion") }
                    }
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if shown.phase == .listening || shown.phase == .waiting {
                    button("Annuler", "xmark", CancelDictationIntent(), Palette.field, Palette.text)
                    button("Envoyer", "arrow.up", SendDictationIntent(), Palette.accent, .white)
                }
            }
            if !shown.text.isEmpty {
                Text(shown.text).font(.subheadline).foregroundStyle(Palette.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func button(_ name: LocalizedStringKey, _ symbol: String, _ intent: some LiveActivityIntent, _ fill: Color, _ color: Color) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(color).frame(width: 42, height: 42).background(fill, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(name))
    }
}
