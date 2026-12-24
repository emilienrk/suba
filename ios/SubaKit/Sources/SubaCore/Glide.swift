import Foundation

/// How the list follows an answer that grows by one line at a time. Like a spring that never goes past its end: it keeps its
/// speed from one line to the next, where going faster at each new line reads as a jump.
public struct Glide: Sendable {
    private static let stiffness = 12.0  // by second: higher stays closer to the text, and is less even

    private var speed = 0.0
    /// The part of a pixel that is still to be moved.
    private var owed = 0.0

    public init() {}

    /// What to move by in this frame, in whole pixels of `scale`. All of `distance` means that it has arrived.
    public mutating func advance(_ distance: Double, _ seconds: Double, scale: Double) -> Double {
        let left = distance - owed
        if speed * left < 0 { speed = 0 }  // it turns back
        let pull = speed - Self.stiffness * left, decay = exp(-Self.stiffness * seconds)
        let step = left + (pull * seconds - left) * decay
        speed = (speed - Self.stiffness * pull * seconds) * decay
        guard abs(left) > 0.3, abs(step) < abs(left) else {
            self = Glide()
            return distance
        }
        let moved = ((owed + step) * scale).rounded() / scale
        owed += step - moved
        return moved
    }
}
