import SubaCore
import SwiftUI

/// Bars from left to right, as many as there is room for.
struct WaveformView: View {
    enum Shape {
        /// A whole sound. What is after `progress` is dimmed.
        case whole(progress: Double)
        /// The last bars of a sound that goes on, pushed to the left by the new ones.
        case live
    }

    let heights: [Double]
    let shape: Shape
    let color: Color

    private static let bar: CGFloat = 3, gap: CGFloat = 3

    var body: some View {
        Canvas { context, size in
            let count = max(Int((size.width + Self.gap) / (Self.bar + Self.gap)), 1)
            let bars = switch shape {
            case .whole: Waveform.bars(heights, count: count)
            case .live: Array(repeating: 0, count: max(count - heights.count, 0)) + heights.suffix(count)
            }
            for (index, bar) in bars.enumerated() {
                let height = max(size.height * bar, Self.bar)
                let place = CGRect(
                    x: CGFloat(index) * (Self.bar + Self.gap), y: (size.height - height) / 2, width: Self.bar, height: height)
                let isDimmed = if case .whole(let progress) = shape { Double(index) >= progress * Double(count) } else { false }
                context.fill(Path(roundedRect: place, cornerRadius: Self.bar / 2), with: .color(color.opacity(isDimmed ? 0.45 : 1)))
            }
        }
        .accessibilityHidden(true)
    }
}

extension Double {
    /// "0:09"
    var minutesAndSeconds: String { Duration.seconds(self).formatted(
        .time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 0, roundFractionalSeconds: .down))) }
}
