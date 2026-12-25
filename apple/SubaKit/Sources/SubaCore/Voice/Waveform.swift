import AVFAudio
import Foundation

/// The shape of a sound, as heights between 0 and 1.
public enum Waveform {
    /// How many go with a file: enough for a bubble on the widest iPhone.
    static let stored = 48
    /// Under this, in decibels, a voice is only the noise of the room.
    private static let quietest: Float = -50

    public static func height(decibels: Float) -> Double {
        Double(min(max(1 - decibels / quietest, 0), 1))
    }

    /// The same shape with another number of bars.
    public static func bars(_ heights: [Double], count: Int) -> [Double] {
        guard !heights.isEmpty, count > 0 else { return Array(repeating: 0, count: max(count, 0)) }
        return (0..<count).map { bar in
            let start = bar * heights.count / count, end = max((bar + 1) * heights.count / count, start + 1)
            return heights[start..<end].reduce(0, +) / Double(end - start)
        }
    }

    /// What goes with a file. The loudest bar is full, so that a voice heard from afar has a shape too.
    static func compact(_ heights: [Double]) -> [Double] {
        let bars = bars(heights, count: min(stored, heights.count))
        guard let loudest = bars.max(), loudest > 0.1 else { return bars.map { _ in 0 } }
        return bars.map { ($0 / loudest * 100).rounded() / 100 }
    }
}

@available(macOS 27, *)
extension AVReadOnlyAudioPCMBuffer {
    /// How loud the first channel is, between 0 and 1.
    public var height: Double {
        guard frameLength > 0, case .float(let samples) = channelData(0) else { return 0 }
        var sum: Float = 0
        for index in samples.indices { sum += samples[index] * samples[index] }
        return Waveform.height(decibels: 10 * log10(max(sum / Float(samples.count), 1e-16)))
    }
}
