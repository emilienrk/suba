import Foundation

/// A chart ready to be drawn: where each value goes, and what to call it.
public struct ChartPlot: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public var index: Int
        public var place: Double
        public var value: Double
    }

    public struct Series: Equatable, Sendable {
        public var name: String
        public var values: [Double?]
        /// Cut where a value is missing: a line must not cross the gap.
        public var runs: [[Point]]
    }

    public struct Slice: Equatable, Sendable {
        public var name: String
        public var value: Double
        public var share: Double
    }

    /// Bars for a pie that would lie: several series, or a value under zero.
    public let kind: Block.Chart.Kind
    public let unit: String
    public let series: [Series]
    /// What each x is called when it is read, and on the axis.
    public let names: [String]
    public let ticks: [String]
    /// Where each x is: by its date when they all are dates, one after the other if not.
    public let places: [Double]
    public let isDated: Bool
    /// The parts of a pie. The smallest ones go together when there are more than eight.
    public let slices: [Slice]
    private let locale: Locale

    public init(_ chart: Block.Chart, _ words: DateWords = DateWords()) {
        locale = words.calendar.locale ?? .current
        unit = chart.unit
        let moments = chart.x.compactMap { Moment($0, timeZone: words.calendar.timeZone) }
        isDated = moments.count == chart.x.count && !chart.x.isEmpty
        let isDated = isDated
        let order = isDated ? moments.indices.sorted { moments[$0].date < moments[$1].date } : Array(chart.x.indices)
        if isDated {
            let isOneDay = moments.allSatisfy { $0.hasTime && words.calendar.isDate($0.date, inSameDayAs: moments[0].date) }
            names = order.map { words.at(moments[$0]) }
            ticks = order.map { index in
                let moment = moments[index]
                if isOneDay { return words.time(moment.date) }
                return moment.hasTime ? "\(words.brief(moment.date)), \(words.time(moment.date))" : words.brief(moment.date)
            }
        } else {
            (names, ticks) = (chart.x, chart.x)
        }
        let places = isDated && chart.kind != .bar ? order.map { moments[$0].date.timeIntervalSince1970 } : order.indices.map(Double.init)
        self.places = places
        series = chart.series.enumerated().map { number, one in
            let values = order.map { $0 < one.values.count ? one.values[$0] : nil }
            var runs: [[Point]] = [], isCut = true
            for (index, value) in values.enumerated() {
                if let value {
                    let point = Point(index: index, place: places[index], value: value)
                    if isCut { runs.append([point]) } else { runs[runs.count - 1].append(point) }
                }
                isCut = value == nil
            }
            return Series(name: one.name.isEmpty ? String(localized: "Série \(number + 1)", bundle: .module) : one.name,
                          values: values, runs: runs)
        }
        let parts = zip(names, series.first?.values ?? []).compactMap { name, value in value.map { (name: name, value: $0) } }
        let total = parts.map(\.value).reduce(0, +)
        guard chart.kind == .pie, series.count == 1, total > 0, parts.allSatisfy({ $0.value >= 0 }) else {
            kind = chart.kind == .pie ? .bar : chart.kind
            slices = []
            return
        }
        kind = .pie
        var kept = parts
        if parts.count > 8 {
            let smallest = Set(parts.indices.sorted { parts[$0].value > parts[$1].value }.dropFirst(7))
            kept = parts.indices.filter { !smallest.contains($0) }.map { parts[$0] }
            kept.append((String(localized: "Autres", bundle: .module), smallest.map { parts[$0].value }.reduce(0, +)))
        }
        slices = kept.map { Slice(name: $0.name, value: $0.value, share: $0.value / total) }
    }

    /// « 42,5 Go »
    public func words(_ value: Double) -> String {
        let digits = abs(value) >= 0.01 || value == 0 ? 0...2 : 0...6
        return number(value.formatted(.number.precision(.fractionLength(digits)).locale(locale)))
    }

    /// The same on the axis, where room is short: « 12 k ».
    public func brief(_ value: Double) -> String {
        let text = abs(value) < 10_000 ? value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
            : value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
        return unit.count <= 3 ? number(text) : text
    }

    private func number(_ text: String) -> String {
        unit.isEmpty ? text : "\(text)\u{A0}\(unit)"
    }

    /// The x that a finger is closest to.
    public func nearest(_ place: Double) -> Int? {
        places.indices.min { abs(places[$0] - place) < abs(places[$1] - place) }
    }

    /// The x to name on the axis, evenly, `most` of them.
    public func named(most: Int) -> [Int] {
        let step = max(1, Int((Double(names.count) / Double(max(most, 1))).rounded(.up)))
        return Array(stride(from: 0, to: names.count, by: step))
    }
}
