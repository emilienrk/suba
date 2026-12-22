import SubaCore
import SwiftUI

struct TableView: View {
    @Environment(\.contentWidth) private var width
    @Environment(\.bleed) private var bleed
    let table: MarkdownTable

    var body: some View {
        // A scroll view costs as much as the rest of the row: only where columns cannot be made to fit.
        if TableLayout.narrowest(columns: table.header.count) <= width {
            cells
        } else {
            ScrollView(.horizontal) { cells }
                .contentMargins(.horizontal, bleed, for: .scrollContent)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .padding(.horizontal, -bleed)
        }
    }

    private var cells: some View {
        TableLayout(columns: table.header.count, alignments: table.alignments, width: width) {
            ForEach(table.header.indices, id: \.self) { column in
                cell(table.header[column], column: column)
                    .fontWeight(.medium)
                    .foregroundStyle(Palette.muted)
            }
            Rectangle().fill(Palette.line)
            ForEach(table.rows.indices, id: \.self) { row in
                ForEach(table.header.indices, id: \.self) { column in
                    cell(column < table.rows[row].count ? table.rows[row][column] : "", column: column)
                }
            }
        }
    }

    private func cell(_ text: AttributedString, column: Int) -> some View {
        InlineView(text: text, font: .subheadline.monospacedDigit(), factor: 1.35)
            .multilineTextAlignment(table.alignments[column].text)
    }
}

extension MarkdownTable.Alignment {
    fileprivate var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Columns as wide as their content, stretched to the width when there is room. A long text wraps, and only then does
/// the table scroll. The views come as the header, its line, then the rows.
private struct TableLayout: Layout {
    let columns: Int
    let alignments: [MarkdownTable.Alignment]
    let width: CGFloat

    private static let gap: CGFloat = 16, padding: CGFloat = 7, widest: CGFloat = 220, narrowest: CGFloat = 110

    static func narrowest(columns: Int) -> CGFloat {
        CGFloat(columns) * narrowest + CGFloat(max(columns - 1, 0)) * gap
    }

    struct Cache {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        guard columns > 0 else { return Cache() }
        var widths = [CGFloat](repeating: 0, count: columns)
        for index in subviews.indices where index != columns {
            let column = (index > columns ? index - 1 : index) % columns
            widths[column] = max(widths[column], subviews[index].sizeThatFits(.unspecified).width)
        }
        widths = widths.map { min($0.rounded(.up), Self.widest) }
        let room = width - Self.gap * CGFloat(columns - 1), sum = widths.reduce(0, +)
        if sum < room {
            widths = widths.map { $0 + (room - sum) * $0 / max(sum, 1) }
        } else {
            let spare = widths.map { max(0, $0 - Self.narrowest) }, total = spare.reduce(0, +)
            if total >= sum - room, total > 0 {
                widths = zip(widths, spare).map { $0 - (sum - room) * $1 / total }
            }
        }
        let rows = (subviews.count - 1) / columns
        let heights = (0..<rows).map { row in
            (0..<columns).map { column in
                subviews[index(row: row, column: column)].sizeThatFits(.init(width: widths[column], height: nil)).height
            }.max()! + 2 * Self.padding
        }
        return Cache(widths: widths, heights: heights)
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.widths.reduce(0, +) + Self.gap * CGFloat(max(columns - 1, 0)), height: cache.heights.reduce(1, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for row in cache.heights.indices {
            var x = bounds.minX
            for column in 0..<columns {
                let share: CGFloat = switch alignments[column] {
                case .leading: 0
                case .center: 0.5
                case .trailing: 1
                }
                subviews[index(row: row, column: column)].place(
                    at: CGPoint(x: x + cache.widths[column] * share, y: y + Self.padding),
                    anchor: UnitPoint(x: share, y: 0), proposal: .init(width: cache.widths[column], height: nil))
                x += cache.widths[column] + Self.gap
            }
            y += cache.heights[row]
            if row == 0 {
                subviews[columns].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: 1))
                y += 1
            }
        }
    }

    private func index(row: Int, column: Int) -> Int {
        row == 0 ? column : row * columns + column + 1
    }
}
