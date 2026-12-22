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

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: .circle)
            .accessibilityHidden(true)
    }
}
