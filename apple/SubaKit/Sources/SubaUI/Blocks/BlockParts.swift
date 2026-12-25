import SwiftUI

extension View {
    func card() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: .rect(cornerRadius: 20))
    }

    /// The box of a control, inside a card.
    func fieldBox() -> some View {
        padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: Touch.size, alignment: .leading)
            .background(Palette.field, in: .rect(cornerRadius: 14))
            .textFieldStyle(.plain)
    }
}

/// The box of a text field, which takes the keyboard wherever it is touched: the field itself is only as tall as its text.
struct TypingBox: ViewModifier {
    @FocusState private var isFocused

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .fieldBox()
            .contentShape(.rect(cornerRadius: 14))
            .onTapGesture { isFocused = true }
    }
}

struct BlockButtonStyle: ButtonStyle {
    var fill = Palette.field
    var ink = Palette.text
    var font = Font.callout
    @Environment(\.isEnabled) private var isEnabled

    static let main = BlockButtonStyle(fill: Palette.accent, ink: .white)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font.weight(.semibold))
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Touch.size)
            .background(fill, in: .rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.6 : isEnabled ? 1 : 0.45)
    }
}

/// The words of a button, whose room a spinner takes while it works.
struct WorkingLabel: View {
    let texts: [Text]
    var shown = 0
    let isWorking: Bool

    var body: some View {
        SteadyText(texts: texts, shown: shown, alignment: .center)
            .opacity(isWorking ? 0 : 1)
            .overlay { if isWorking { ProgressView() } }
    }
}

/// One text among others, in the room of the longest: the row keeps its height when the words change.
struct SteadyText: View {
    let texts: [Text]
    let shown: Int
    var alignment = Alignment.topLeading

    var body: some View {
        ZStack(alignment: alignment) {
            ForEach(texts.indices, id: \.self) { index in
                if index == shown { texts[index] } else { texts[index].hidden() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The clock of what waits to be sent. It comes late: with a network, the answer has left before.
struct WaitingMark: View {
    @State private var isLate = false

    var body: some View {
        Image(systemName: "clock")
            .opacity(isLate ? 1 : 0)
            .accessibilityLabel(Text("En attente d'envoi", bundle: .module))
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                isLate = true
            }
    }
}

/// Side by side when their words hold on one line, two by two when there are more, or one above the other.
struct ButtonsLayout: Layout {
    private static let gap: CGFloat = 8

    /// How wide a button is next to the others.
    struct Share: LayoutValueKey { static let defaultValue: CGFloat = 1 }

    struct Cache {
        var width: CGFloat = -1
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(Self.gap * CGFloat(max(subviews.count - 1, 0)), +)
        let width = proposal.width.map { $0.isFinite ? $0 : ideal } ?? ideal
        arrange(subviews, width: width, cache: &cache)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        arrange(subviews, width: bounds.width, cache: &cache)
        for (subview, frame) in zip(subviews, cache.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, cache: inout Cache) {
        guard cache.width != width else { return }
        cache = Cache(width: width)
        let lines = lines(subviews, width: width)
        for line in lines {
            let widths = Self.widths(line.map { subviews[$0][Share.self] }, in: width)
            let height = zip(line, widths).map { subviews[$0].sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0
            if cache.height > 0 { cache.height += Self.gap }
            var x: CGFloat = 0
            for each in widths {
                cache.frames.append(CGRect(x: x, y: cache.height, width: each, height: height))
                x += each + Self.gap
            }
            cache.height += height
        }
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [[Int]] {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        for columns in [subviews.count, 2] where columns <= 3 && columns > 1 {
            let lines = stride(from: 0, to: subviews.count, by: columns).map { Array($0..<min($0 + columns, subviews.count)) }
            let fits = lines.allSatisfy { line in
                zip(line, Self.widths(line.map { subviews[$0][Share.self] }, in: width)).allSatisfy { ideals[$0] <= $1 }
            }
            if fits { return lines }
        }
        return subviews.indices.map { [$0] }
    }

    private static func widths(_ shares: [CGFloat], in width: CGFloat) -> [CGFloat] {
        let room = width - gap * CGFloat(shares.count - 1), total = shares.reduce(0, +)
        return shares.map { room * $0 / total }
    }
}
