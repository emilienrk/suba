import SubaCore
import SwiftUI

/// The bubble of a voice note: it is played, and its words unfold.
public struct VoiceNoteView: View {
    /// While it is the one that the player has.
    public struct Playback: Equatable {
        public enum State { case loading, playing, paused }

        var state: State
        /// From 0 to 1.
        var progress: Double
        var speed: Double

        public init(_ state: State, progress: Double, speed: Double) {
            self.state = state
            self.progress = progress
            self.speed = speed
        }

        public var isPlaying: Bool { state == .playing }
        public var isLoading: Bool { state == .loading }
        public var speedLabel: String { "\(speed.formatted())×" }
    }

    public enum Action {
        case toggle
        /// From 0 to 1.
        case seek(Double)
        case changeSpeed
    }

    @Environment(\.contentWidth) private var width
    @Environment(\.bubble) private var bubble
    @Environment(\.dynamicTypeSize) private var typeSize
    private let info: File.Info
    private let playback: Playback?
    @Binding private var isUnfolded: Bool
    private let perform: (Action) -> Void
    @ScaledMetric(relativeTo: .subheadline) private var fade: CGFloat = 28
    @State private var isCut = false
    @State private var waveformWidth: CGFloat = 1

    /// `isUnfolded` is kept by the list: a cell forgets.
    public init(_ info: File.Info, playback: Playback?, isUnfolded: Binding<Bool>, perform: @escaping (Action) -> Void) {
        self.info = info
        self.playback = playback
        _isUnfolded = isUnfolded
        self.perform = perform
    }

    private var isPlaying: Bool { playback?.state == .playing }
    private var seconds: Double { info.seconds ?? 0 }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                button
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        waveform
                        time
                    }
                } else {
                    waveform
                    time
                }
            }
            if let transcript = info.transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !transcript.isEmpty { words(transcript) }
        }
        .foregroundStyle(bubble.words)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: width * 0.81)
        .background(bubble.fill, in: .rect(
            topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20))
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var button: some View {
        Button { perform(.toggle) } label: {
            Group {
                if playback?.state == .loading {
                    ProgressView().tint(bubble.fill)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.system(size: 19))
                }
            }
            .foregroundStyle(bubble.fill)
            .frame(width: Touch.size, height: Touch.size)
            .background(bubble.words, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(isPlaying ? "Mettre le vocal en pause" : "Écouter le vocal", bundle: .module))
        .accessibilityValue(Text(verbatim: seconds.minutesAndSeconds))
        .accessibilityIdentifier("voice-play")
    }

    private var waveform: some View {
        WaveformView(heights: info.waveform ?? [], shape: .whole(progress: playback?.progress ?? 1), color: bubble.words)
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { waveformWidth = $0 }
            // Without a drag, which would take the list away from the finger.
            .onTapGesture { place in perform(playback == nil ? .toggle : .seek(place.x / waveformWidth)) }
    }

    @ViewBuilder private var time: some View {
        if let playback {
            Button { perform(.changeSpeed) } label: {
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 1) {
                    Text(verbatim: (seconds * playback.progress).minutesAndSeconds)
                    Text(verbatim: "\(playback.speed.formatted())×").fontWeight(.semibold)
                }
                .font(.footnote.monospacedDigit())
                .frame(minWidth: Touch.size, minHeight: Touch.size, alignment: .trailing)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Vitesse de lecture", bundle: .module))
            .accessibilityValue(Text(verbatim: "\(playback.speed.formatted())×"))
            .accessibilityIdentifier("voice-speed")
        } else {
            Text(verbatim: seconds.minutesAndSeconds)
                .font(.footnote.monospacedDigit())
                .accessibilityHidden(true)  // the button says it
        }
    }

    private func words(_ transcript: String) -> some View {
        Text(transcript)
            .font(.subheadline)
            .lineHeight(.multiple(factor: 1.35))
            .lineLimit(isUnfolded ? nil : typeSize.isAccessibilitySize ? 6 : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onPreferenceChange(Text.LayoutKey.self) { layouts in
                isCut = layouts.contains { layout in layout.layout.isTruncated }
            }
            // Over the end of the last line: a line more would change the height of the message after it was measured.
            .overlay(alignment: .bottomTrailing) {
                if isCut, !isUnfolded {
                    Text("Tout lire", bundle: .module)
                        .font(.subheadline.weight(.semibold))
                        .lineHeight(.multiple(factor: 1.35))
                        .padding(.leading, fade)
                        .background(LinearGradient(
                            stops: [.init(color: bubble.fill.opacity(0), location: 0), .init(color: bubble.fill, location: 0.25)],
                            startPoint: .leading, endPoint: .trailing))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
            .onTapGesture { if isCut || isUnfolded { isUnfolded.toggle() } }
            .accessibilityIdentifier("voice-words")
    }
}
