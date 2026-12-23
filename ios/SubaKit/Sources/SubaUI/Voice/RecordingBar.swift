import SubaCore
import SwiftUI

/// What takes the place of the text field while a voice note is recorded, on the left of `MicrophoneButton`.
public struct RecordingBar: View {
    public enum State { case starting, recording, paused }
    public enum Action { case cancel, pause, resume }

    private let gesture: VoiceGesture
    private let state: State
    private let seconds: Double
    private let heights: [Double]
    private let perform: (Action) -> Void

    /// `heights` are the last ones, between 0 and 1.
    public init(
        _ gesture: VoiceGesture, state: State, seconds: Double, heights: [Double], perform: @escaping (Action) -> Void
    ) {
        self.gesture = gesture
        self.state = state
        self.seconds = seconds
        self.heights = heights
        self.perform = perform
    }

    public var body: some View {
        HStack(spacing: 8) {
            if gesture.isLocked {
                Button { perform(.cancel) } label: { symbol("trash", color: Palette.danger) }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(Text("Supprimer le vocal", bundle: .module))
                    .accessibilityIdentifier("voice-cancel")
            }
            HStack(spacing: 10) {
                RecordingDot(isBlinking: state == .recording)
                Text(verbatim: seconds.minutesAndSeconds)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .fixedSize()
                    .accessibilityIdentifier("voice-time")
                if gesture.isLocked { controls } else { hint }
            }
            .padding(.leading, 16)
            .padding(.trailing, gesture.isLocked ? 0 : 16)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)  // a single line, on the width of the screen
    }

    @ViewBuilder private var controls: some View {
        if state == .paused {
            Text("En pause", bundle: .module)
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            WaveformView(heights: heights, shape: .live, color: Palette.muted)
                .frame(height: 24)
                .frame(maxWidth: .infinity)
        }
        Button { perform(state == .paused ? .resume : .pause) } label: {
            symbol(state == .paused ? "mic.fill" : "pause.fill", color: state == .paused ? Palette.danger : Palette.text)
        }
        .buttonStyle(.plain)
        .disabled(state == .starting)
        .accessibilityLabel(Text(state == .paused ? "Continuer le vocal" : "Mettre le vocal en pause", bundle: .module))
        .accessibilityIdentifier("voice-pause")
    }

    private var hint: some View {
        ViewThatFits(in: .horizontal) {
            hint("Glisse pour annuler")
            hint("Annuler")
            Image(systemName: "chevron.left")
        }
        .font(.subheadline)
        .foregroundStyle(gesture.canceling > 0.6 ? Palette.danger : Palette.muted)
        .opacity(1 - gesture.canceling * 0.6)
        .offset(x: -gesture.canceling * 40)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Label { Text(text, bundle: .module) } icon: { Image(systemName: "chevron.left") }
            .labelIconToTitleSpacing(6)
            .lineLimit(1)
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }
}

private struct RecordingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isBlinking: Bool

    var body: some View {
        Circle()
            .fill(Palette.danger)
            .frame(width: 10, height: 10)
            .phaseAnimator([1, 0.25]) { dot, opacity in
                dot.opacity(isBlinking && !reduceMotion ? opacity : 1)
            } animation: { _ in .easeInOut(duration: 0.7) }
            .accessibilityHidden(true)
    }
}
