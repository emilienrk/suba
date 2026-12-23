/// The microphone button: a touch dictates, holding it records. Sliding to the left cancels, and up locks the recording, which
/// then goes on without a finger.
public struct VoiceGesture: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle, pressed, holding
        /// The next touch of the button sends.
        case locked(isPressed: Bool)
    }

    public enum Outcome: Equatable, Sendable { case dictate, start, lock, cancel, send }

    /// How long a touch lasts before it records.
    public static let holdDelay: Duration = .milliseconds(250)
    /// In points.
    public static let cancelDistance = 110.0, lockDistance = 72.0
    private static let slack = 12.0

    public private(set) var phase = Phase.idle
    /// How far the finger is on the way to each, from 0 to 1. One at most is not 0: a finger never slides straight.
    public private(set) var canceling = 0.0, locking = 0.0

    public init() {}

    public var isRecording: Bool {
        switch phase {
        case .idle, .pressed: false
        case .holding, .locked: true
        }
    }

    public var isLocked: Bool { if case .locked = phase { true } else { false } }

    public mutating func press() {
        switch phase {
        case .idle: phase = .pressed
        case .locked: phase = .locked(isPressed: true)
        case .pressed, .holding: break
        }
    }

    /// The touch has lasted for `holdDelay`.
    public mutating func hold() -> Outcome? {
        guard phase == .pressed else { return nil }
        phase = .holding
        return .start
    }

    /// Where the finger is, from where it began.
    public mutating func move(x: Double, y: Double) -> Outcome? {
        switch phase {
        case .pressed where max(abs(x), abs(y)) > Self.slack: end()  // it was a scroll
        case .holding:
            let isSideways = abs(x) >= abs(y)
            canceling = isSideways ? min(max(-x - Self.slack, 0) / Self.cancelDistance, 1) : 0
            locking = isSideways ? 0 : min(max(-y - Self.slack, 0) / Self.lockDistance, 1)
            if canceling == 1 {
                end()
                return .cancel
            }
            if locking == 1 {
                lock()
                return .lock
            }
        case .idle, .pressed, .locked: break
        }
        return nil
    }

    public mutating func release() -> Outcome? {
        switch phase {
        case .idle: return nil
        case .locked(isPressed: false): return nil  // the finger that locked it
        case .pressed:
            end()
            return .dictate
        case .holding, .locked(isPressed: true):
            end()
            return .send
        }
    }

    /// iOS took the finger away, for a call or an alert. Nothing was decided: the recording waits for a choice.
    public mutating func lose() -> Outcome? {
        switch phase {
        case .idle: return nil
        case .pressed:
            end()
            return nil
        case .locked:
            lock()
            return nil
        case .holding:
            lock()
            return .lock
        }
    }

    /// Without holding, for VoiceOver.
    public mutating func startLocked() {
        lock()
    }

    /// The recording is over, by another button or because it could not start.
    public mutating func end() {
        self = VoiceGesture()
    }

    private mutating func lock() {
        end()
        phase = .locked(isPressed: false)
    }
}
