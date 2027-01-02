import SwiftUI

/// How much of a limit of a subscription is used, or is left.
public struct QuotaBar: View {
    private let percent: Double
    private let isLow: Bool
    private let track: Color

    public init(percent: Double, isLow: Bool, track: Color = Palette.field) {
        (self.percent, self.isLow, self.track) = (percent, isLow, track)
    }

    public var body: some View {
        GeometryReader { area in
            Capsule().fill(track).overlay(alignment: .leading) {
                Capsule().fill(isLow ? Palette.danger : Palette.accent).frame(width: percent > 0 ? max(8, area.size.width * min(percent, 100) / 100) : 0)
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}
