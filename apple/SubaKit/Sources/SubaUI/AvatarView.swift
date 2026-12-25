import SubaCore
import SwiftUI

public struct AvatarView: View {
    private let symbol: String
    private let color: Color
    private let size: CGFloat

    public init(symbol: String, color: Color, size: CGFloat = 44) {
        self.symbol = symbol
        self.color = color
        self.size = size
    }

    /// Of an agent. One that has no avatar yet gets the one of the mockup.
    public init(_ avatar: Agent.Avatar?, size: CGFloat = 44) {
        self.init(symbol: avatar?.symbol ?? "sparkle", color: avatar?.color.flatMap(Color.init(hex:)) ?? Color(hex: "#2563c9")!, size: size)
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: .circle)
            .accessibilityHidden(true)
    }
}

extension Color {
    /// `#0f766e`. Null when it is something else.
    public init?(hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}
