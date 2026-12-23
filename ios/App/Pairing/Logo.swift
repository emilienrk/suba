import SubaUI
import SwiftUI

/// The ring of the icon, open at the top right.
struct Ring: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        // The proportions of `AppIcon.icon/Assets/ring.svg`: the two sides of the opening are parallel.
        let outer = min(rect.width, rect.height) / 2, inner = outer * 156 / 328, half = outer * 44 / 328
        let center = CGPoint(x: rect.midX, y: rect.midY), opening = Angle.degrees(-45)
        let far = Angle.radians(asin(half / outer)), near = Angle.radians(asin(half / inner)), turn = Angle.degrees(360)
        var path = Path()
        path.addRelativeArc(center: center, radius: outer, startAngle: opening + far, delta: turn - far * 2)
        path.addRelativeArc(center: center, radius: inner, startAngle: opening - near, delta: near * 2 - turn)
        path.closeSubpath()
        return path
    }
}

/// It turns into its place, and goes on turning while `isBusy`.
struct Logo: View {
    let size: CGFloat
    var isBusy = false
    @Environment(\.accessibilityReduceMotion) private var isStill
    @State private var isThere = false

    var body: some View {
        Ring()
            .fill(Palette.text)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(isBusy && !isStill ? 360 : 0))
            .animation(isBusy && !isStill ? .linear(duration: 3).repeatForever(autoreverses: false) : .default, value: isBusy)
            .rotationEffect(.degrees(isThere || isStill ? 0 : -150))
            .scaleEffect(isThere || isStill ? 1 : 0.85)
            .opacity(isThere ? 1 : 0)
            .onAppear { withAnimation(.spring(duration: 1.2, bounce: 0.2)) { isThere = true } }
            .accessibilityHidden(true)
    }
}
