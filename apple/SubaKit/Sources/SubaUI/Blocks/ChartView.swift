import Charts
import SubaCore
import SwiftUI

/// A chart, with a line above it that says the value under the finger. The names of the series are below, each with its color
/// and its drawing: a dash, a shape or a texture, so that the color is never alone to tell them apart.
public struct ChartView: View {
    private let title: String
    private let plot: ChartPlot
    @State private var chosen: Int?
    @Environment(\.contentWidth) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var scale: CGFloat = 1

    public init(_ chart: Block.Chart) {
        title = chart.title
        plot = ChartPlot(chart)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if !title.isEmpty {
                    Text(title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                }
                reading.font(.subheadline).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.6)
            }
            chart
                .chartLegend(.hidden)
                .chartPlotStyle { $0.clipped() }
                .frame(height: height)
                .dynamicTypeSize(...Self.largest)
                .accessibilityElement()
                .accessibilityLabel(title.isEmpty ? String(localized: "Graphique", bundle: .module) : title)
                .accessibilityChildren { values }
                .accessibilityHidden(plot.kind == .pie)  // its parts are named below, with their values
            if plot.kind == .pie { parts } else if plot.series.count > 1 { names }
        }
    }

    /// For VoiceOver, an element for each x with all its values. Those that iOS makes by itself speak of ranges of numbers.
    private var values: some View {
        let layout = isSideways ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(plot.names.indices, id: \.self) { index in
                let said = plot.series.map { plot.series.count == 1 ? said($0.values[index]) : "\($0.name) \(said($0.values[index]))" }
                Color.clear.accessibilityElement().accessibilityLabel(plot.names[index]).accessibilityValue(said.joined(separator: ", "))
            }
        }
    }

    // MARK: Reading a value

    private var reading: Text {
        guard let chosen else { return Text("Touche pour lire une valeur", bundle: .module) }
        if plot.kind == .pie { return pair(plot.slices[chosen].name, plot.words(plot.slices[chosen].value)) }
        return plot.series.count == 1 ? pair(plot.names[chosen], said(plot.series[0].values[chosen])) : Text(plot.names[chosen])
    }

    private func pair(_ name: String, _ value: String) -> Text {
        Text("\(name) : \(Text(value).fontWeight(.semibold).foregroundStyle(Palette.text))", bundle: .module)
    }

    private func said(_ value: Double?) -> String { value.map(plot.words) ?? "–" }

    /// The own gesture of the charts of iOS gives up the value when the finger leaves. Here it stays, to be read.
    private func tap(_ find: @escaping (ChartProxy, CGPoint) -> Int?) -> (ChartProxy) -> AnyGesture<Void> {
        { chart in
            AnyGesture(SpatialTapGesture().onEnded { tap in
                if let index = find(chart, tap.location) { chosen = index }
            }.map { _ in })
        }
    }

    private func slice(_ chart: ChartProxy, _ point: CGPoint) -> Int? {
        guard let angle: Double = chart.value(atAngle: chart.angle(at: point)) else { return nil }
        var sum = 0.0
        return plot.slices.firstIndex { sum += $0.value; return angle <= sum }
    }

    // MARK: Drawing

    @ViewBuilder private var chart: some View {
        switch plot.kind {
        case .pie:
            Chart { slices }
                .chartGesture(tap(slice))
        case .bar where isSideways:
            Chart { bars }
                .chartYScale(domain: plot.names.indices.map(String.init))
                .chartYAxis {
                    AxisMarks(preset: .extended, position: .leading, values: plot.names.indices.map(String.init)) { mark in
                        AxisValueLabel(horizontalSpacing: 8) {
                            // Its place is where the bars of this name begin, and not their middle.
                            tick(mark.index).lineLimit(2).frame(width: min(tickWidth, 0.36 * width), alignment: .leading).offset(y: band / 2)
                        }
                    }
                }
                .chartXAxis { valueAxis }
                .chartXScale(range: .plotDimension(endPadding: 16))
                .chartGesture(tap { chart, point in chart.value(atY: point.y, as: String.self).flatMap { Int($0) } })
        case .bar:
            // In the middle of the bars that they stand for: under the first or the last one, a date would have no room.
            let all = plot.named(most: most), shift = all.count > 1 ? all[1] / 2 : 0
            let named = all.map { $0 + shift }.filter { $0 + shift <= plot.names.count }
            Chart { bars }
                .chartXScale(domain: plot.names.indices.map(String.init))
                .chartXAxis {
                    AxisMarks(values: named.map(String.init)) { mark in
                        // Charts makes a mark for each bar all the same, and not only for these values.
                        if let index = mark.as(String.self).flatMap({ Int($0) }), named.contains(index) { AxisValueLabel { tick(index) } }
                    }
                }
                .chartYAxis { valueAxis }
                .chartGesture(tap { chart, point in chart.value(atX: point.x, as: String.self).flatMap { Int($0) } })
        default:
            let named = plot.named(most: most), first = plot.places.first ?? 0
            Chart { lines }
                .chartXScale(domain: first...max(plot.places.last ?? 0, first + 1), range: .plotDimension(padding: 14))
                .chartYScale(domain: .automatic(includesZero: plot.kind == .area))
                .chartXAxis {
                    AxisMarks(values: named.map { plot.places[$0] }) { mark in
                        AxisValueLabel(collisionResolution: .disabled, horizontalSpacing: 0) { centered(tick(named[mark.index])) }
                    }
                }
                .chartYAxis { valueAxis }
                .chartGesture(tap { chart, point in chart.value(atX: point.x, as: Double.self).flatMap(plot.nearest) })
        }
    }

    private var valueAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 4)) { mark in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Palette.line)
            let label = Text(plot.brief(mark.as(Double.self) ?? 0)).font(.caption).foregroundStyle(Palette.muted)
            if isSideways {
                AxisValueLabel(collisionResolution: .disabled, horizontalSpacing: 0) { centered(label) }
            } else {
                AxisValueLabel { label }
            }
        }
    }

    /// Under its mark: a label begins there, and the last one would have no room. Without any width, it would not be drawn.
    private func centered(_ label: some View) -> some View {
        label.fixedSize().frame(width: 1)
    }

    private func tick(_ index: Int) -> some View {
        Text(plot.ticks[index]).font(.caption).foregroundStyle(Palette.muted)
    }

    @ChartContentBuilder private var bars: some ChartContent {
        ForEach(plot.series.indices, id: \.self) { number in
            ForEach(plot.series[number].runs.joined().map { $0 }, id: \.index) { point in
                bar(point, number)
                    .foregroundStyle(ChartLook(number).fill)
                    .opacity(chosen == nil || chosen == point.index ? 1 : 0.4)
                    .cornerRadius(4)
            }
        }
    }

    private func bar(_ point: ChartPlot.Point, _ number: Int) -> some ChartContent {
        let value = PlottableValue.value(plot.series[number].name, point.value), place = PlottableValue.value("x", String(point.index))
        let group = PlottableValue.value("series", String(number))
        return Plot {
            if isSideways {
                BarMark(x: value, y: place, height: .ratio(0.72)).position(by: group)
            } else {
                BarMark(x: place, y: value, width: .ratio(0.72)).position(by: group)
            }
        }
    }

    @ChartContentBuilder private var lines: some ChartContent {
        if let chosen { RuleMark(x: .value("x", plot.places[chosen])).foregroundStyle(Palette.muted).lineStyle(StrokeStyle(lineWidth: 1)) }
        ForEach(plot.series.indices, id: \.self) { number in
            let look = ChartLook(number), runs = plot.series[number].runs
            ForEach(runs.indices, id: \.self) { run in
                ForEach(runs[run], id: \.index) { point in
                    let x = PlottableValue.value("x", point.place), y = PlottableValue.value("y", point.value)
                    let series = PlottableValue.value("series", "\(number)-\(run)")
                    if plot.kind == .area {
                        AreaMark(x: x, y: y, series: series, stacking: .unstacked).foregroundStyle(look.color.opacity(0.14))
                    }
                    if plot.kind != .point { LineMark(x: x, y: y, series: series).foregroundStyle(look.color).lineStyle(look.stroke) }
                    if plot.kind == .point || plot.places.count <= 16 || runs[run].count == 1 || chosen == point.index {
                        PointMark(x: x, y: y)
                            .foregroundStyle(look.color)
                            .symbol(look.symbol)
                            .symbolSize(chosen == point.index ? 110 : 48)
                    }
                }
            }
        }
    }

    private var slices: some ChartContent {
        ForEach(plot.slices.indices, id: \.self) { index in
            SectorMark(angle: .value(plot.slices[index].name, plot.slices[index].value), innerRadius: .ratio(0.55), angularInset: 1.5)
                .cornerRadius(4)
                .foregroundStyle(ChartLook(index).fill)
                .opacity(chosen == nil || chosen == index ? 1 : 0.4)
        }
    }

    // MARK: Names of the series

    private var names: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(plot.series.indices, id: \.self) { number in
                row(plot.series[number].name, chosen.map { said(plot.series[number].values[$0]) } ?? "", ChartLook(number))
            }
        }
    }

    private var parts: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(plot.slices.indices, id: \.self) { index in
                let slice = plot.slices[index], share = slice.share.formatted(.percent.precision(.fractionLength(0)))
                row(slice.name, "\(plot.words(slice.value)) · \(share)", ChartLook(index))
                    .fontWeight(chosen == index ? .semibold : .regular)
            }
        }
    }

    private func row(_ name: String, _ value: String, _ look: ChartLook) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        return HStack(spacing: 10) {
            look.key(plot.kind).frame(width: 26, height: 12).accessibilityHidden(true)
            layout {
                Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text(value.isEmpty ? " " : value)
                    .monospacedDigit()
                    .foregroundStyle(plot.kind == .pie ? Palette.muted : Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.7 : 1)
                    .layoutPriority(1)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    // MARK: Room

    /// Past this size the labels of the axes would leave no room to the drawing. The line above it and the names keep theirs.
    private static let largest = DynamicTypeSize.xxLarge

    private var plotWidth: CGFloat { width - 28 - 44 }
    private var tickWidth: CGFloat { CGFloat(plot.ticks.map(\.count).max() ?? 0) * 6.2 * min(scale, 1.3) + 10 }
    private var most: Int { max(1, Int(plotWidth / tickWidth)) }

    /// Names that would not hold under their bars go next to them.
    private var isSideways: Bool {
        plot.kind == .bar && !plot.isDated && (2...12).contains(plot.names.count) && plot.names.count > most
    }

    private var height: CGFloat {
        isSideways ? CGFloat(plot.names.count) * band + 24 : 190
    }

    /// Of a name and its bars, one above the other.
    private var band: CGFloat { max(34, 14 * CGFloat(plot.series.count) + 12) }
}

/// How a series is drawn. The colors are those of the spec, in the order where two neighbors stay apart for a color-blind eye:
/// checked on `card` for both themes, with at worst 7.3 where 8 is the aim, which is why each one also has a drawing of its own.
private struct ChartLook {
    private static let colors = [Palette.link, Palette.codeNumber, Palette.codeKeyword, Palette.codeString, Palette.muted]
    let color: Color
    private let drawing: Int

    /// After five series, the same colors come back with other drawings.
    init(_ index: Int) {
        color = Self.colors[index % 5]
        drawing = (index + index / 4) % 4
    }

    var symbol: BasicChartSymbolShape { [.circle, .square, .triangle, .diamond][drawing] }

    var stroke: StrokeStyle {
        StrokeStyle(lineWidth: 2, lineCap: drawing == 0 ? .round : .butt, lineJoin: .round, dash: [[], [7, 4], [2, 3], [9, 3, 2, 3]][drawing])
    }

    /// For a surface: plain, or with lines cut out of it.
    var fill: AnyShapeStyle {
        guard drawing > 0 else { return AnyShapeStyle(color) }
        let color = color, drawing = drawing, side: CGFloat = 7
        return AnyShapeStyle(.image(Image(size: CGSize(width: side, height: side)) { context in
            context.fill(Path(CGRect(x: 0, y: 0, width: side, height: side)), with: .color(color))
            var lines = Path()
            for shift in [-side, 0, side] {
                if drawing != 2 { lines.move(to: CGPoint(x: shift - 1, y: side + 1)); lines.addLine(to: CGPoint(x: shift + side + 1, y: -1)) }
                if drawing != 1 { lines.move(to: CGPoint(x: shift - 1, y: -1)); lines.addLine(to: CGPoint(x: shift + side + 1, y: side + 1)) }
            }
            context.stroke(lines, with: .color(Palette.card.opacity(0.6)), lineWidth: 1.2)
        }))
    }

    @MainActor @ViewBuilder func key(_ kind: Block.Chart.Kind) -> some View {
        switch kind {
        case .bar, .pie:
            RoundedRectangle(cornerRadius: 3).fill(fill).frame(width: 14)
        case .point:
            symbol.fill(color).frame(width: 9, height: 9)
        default:
            ZStack {
                Path { $0.move(to: CGPoint(x: 0, y: 6)); $0.addLine(to: CGPoint(x: 26, y: 6)) }.stroke(color, style: stroke)
                symbol.fill(color).frame(width: 8, height: 8)
            }
        }
    }
}
