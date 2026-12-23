import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SubaWidgets: WidgetBundle {
    var body: some Widget {
        AnswerActivityWidget()
        DictationActivityWidget()
        QuickWidget()
        QuickCircle()
        QuickControl<NewConversationIntent>()
        QuickControl<DictateIntent>()
        QuickControl<SendPhotoIntent>()
        ProbeActivityWidget()
    }
}

/// Throwaway: what iOS asks for while the microphone is open. The real one comes in A7.
struct ProbeActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ProbeActivity.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "mic.fill").font(.title2)
                VStack(alignment: .leading, spacing: 6) {
                    Text(context.state.status).font(.headline)
                    ProgressView(value: context.state.level)
                }
                Text(context.attributes.startedAt, style: .timer).monospacedDigit().frame(width: 50)
                Button("Arrêter", intent: StopProbeIntent())
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "mic.fill").font(.title2) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.status).font(.headline) }
                DynamicIslandExpandedRegion(.trailing) { Button("Arrêter", intent: StopProbeIntent()) }
                DynamicIslandExpandedRegion(.bottom) { ProgressView(value: context.state.level) }
            } compactLeading: {
                Image(systemName: "mic.fill")
            } compactTrailing: {
                Text(context.attributes.startedAt, style: .timer).monospacedDigit().frame(width: 40)
            } minimal: {
                Image(systemName: "mic.fill")
            }
        }
    }
}
