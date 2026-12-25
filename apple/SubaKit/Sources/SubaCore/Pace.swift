import Foundation

/// How fast received text appears. The speed depends on how far behind the screen is, not on when the text came: a CLI
/// that sends whole paragraphs reads as smoothly as one that sends words.
public struct Pace: Sendable {
    private static let quickest = 0.3, slowest = 1.5, ending = 0.25
    private static let few = 60.0, many = 1_000.0

    private var behind = 0.0
    private var speed = 0.0

    public init() {}

    public var isIdle: Bool { behind <= 0 }

    public mutating func receive(_ characters: Int) {
        behind += Double(characters)
        let share = min(max((behind - Self.few) / (Self.many - Self.few), 0), 1)
        speed = behind / (Self.quickest + share * (Self.slowest - Self.quickest))
    }

    /// The answer is over: what remains comes at once, or nearly.
    public mutating func finish() {
        speed = max(speed, behind / Self.ending)
    }

    /// The number of characters to add after `seconds`.
    public mutating func advance(_ seconds: Double) -> Int {
        let before = behind.rounded(.up)
        behind = max(0, behind - speed * seconds)
        if behind < 0.001 { behind = 0 }
        return Int(before - behind.rounded(.up))
    }
}
