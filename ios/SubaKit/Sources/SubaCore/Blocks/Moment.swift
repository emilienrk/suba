import Foundation

/// A date as an agent writes it: `2026-12-23`, or `2026-12-23T18:00`, by the clock of the iPhone unless it names another.
public struct Moment: Hashable, Sendable {
    public var date: Date
    /// False for a whole day.
    public var hasTime: Bool

    public init(_ date: Date, hasTime: Bool) {
        self.date = date
        self.hasTime = hasTime
    }

    public init?(_ text: String, timeZone: TimeZone = .current) {
        let shape = /(\d{4})-(\d\d)-(\d\d)(?:[T ](\d\d):(\d\d)(?::(\d\d)(?:\.\d+)?)?(Z|[+-]\d\d:?\d\d)?)?/
        guard let match = text.wholeMatch(of: shape) else { return nil }
        let parts = DateComponents(
            year: Int(match.1), month: Int(match.2), day: Int(match.3), hour: match.4.flatMap { Int($0) },
            minute: match.5.flatMap { Int($0) }, second: match.6.flatMap { Int($0) })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = match.7.map { zone in
            let digits = zone.filter(\.isNumber), minutes = (Int(digits.prefix(2)) ?? 0) * 60 + (Int(digits.suffix(2)) ?? 0)
            return TimeZone(secondsFromGMT: (zone.hasPrefix("-") ? -60 : 60) * minutes) ?? timeZone
        } ?? timeZone
        guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
        self.init(date, hasTime: match.4 != nil)
    }

    /// As an agent writes it.
    public var text: String { hasTime ? "\(Self.day(date))T\(Self.time(date))" : Self.day(date) }

    /// `2026-12-23`, as the server's forms have it.
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }

    /// `18:05`.
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        String(date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).time(includingFractionalSeconds: false)).prefix(5))
    }

    /// The date of `18:05`, today.
    public init?(time text: String, now: Date = .now, timeZone: TimeZone = .current) {
        self.init("\(Self.day(now, timeZone: timeZone))T\(text)", timeZone: timeZone)
    }
}

/// Dates in words, close to how one says them.
public struct DateWords: Sendable {
    public var now: Date
    public var calendar: Calendar

    public init(now: Date = .now, calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
    }

    /// « demain à 18 h », « mercredi 23 décembre à 18 h 05 ».
    public func at(_ moment: Moment) -> String {
        guard moment.hasTime else { return day(moment.date) }
        return String(localized: "\(day(moment.date)) à \(time(moment.date))", bundle: .module)
    }

    /// « demain, de 18 h à 19 h », or « du mardi 22 décembre à 18 h au mercredi 23 décembre à 2 h ».
    public func between(_ start: Moment, _ end: Moment) -> String {
        guard start.hasTime, end.hasTime else { return days(start, end) }
        guard !calendar.isDate(start.date, inSameDayAs: end.date) else {
            guard start.date != end.date else { return at(start) }
            return String(localized: "\(day(start.date)), de \(time(start.date)) à \(time(end.date))", bundle: .module)
        }
        let from = String(localized: "\(date(start.date)) à \(time(start.date))", bundle: .module)
        let to = String(localized: "\(date(end.date)) à \(time(end.date))", bundle: .module)
        return String(localized: "du \(from) au \(to)", bundle: .module)
    }

    /// « du 22 au 29 décembre ». Midnight ends the day before.
    public func days(_ start: Moment, _ end: Moment) -> String {
        let last = end.hasTime && calendar.startOfDay(for: end.date) == end.date && end.date > start.date
            ? end.date.addingTimeInterval(-1) : end.date
        guard !calendar.isDate(start.date, inSameDayAs: last) else { return day(start.date) }
        let sameMonth = calendar.isDate(start.date, equalTo: last, toGranularity: .month)
        let from = sameMonth ? first(start.date.formatted(style.day())) : short(start.date)
        return String(localized: "du \(from) au \(short(last))", bundle: .module)
    }

    /// « aujourd'hui », « mercredi 23 décembre ».
    public func day(_ date: Date) -> String {
        let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
        return switch distance {
        case -1: String(localized: "hier", bundle: .module)
        case 0: String(localized: "aujourd'hui", bundle: .module)
        case 1: String(localized: "demain", bundle: .module)
        default: self.date(date)
        }
    }

    /// « 18 h », « 18 h 05 », on one line.
    public func time(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date), hour = parts.hour ?? 0, minute = parts.minute ?? 0
        guard minute > 0 else { return String(localized: "\(hour)\u{A0}h", bundle: .module) }
        return String(localized: "\(hour)\u{A0}h\u{A0}\(minute < 10 ? "0" : "")\(String(minute))", bundle: .module)
    }

    /// « 22 déc. »
    func brief(_ date: Date) -> String {
        first(date.formatted(style.day().month(.abbreviated)))
    }

    private func date(_ date: Date) -> String {
        first(date.formatted(isThisYear(date) ? style.weekday(.wide).day().month(.wide) : style.weekday(.wide).day().month(.wide).year()))
    }

    /// « 22 décembre »
    func short(_ date: Date) -> String {
        first(date.formatted(isThisYear(date) ? style.day().month(.wide) : style.day().month(.wide).year()))
    }

    /// « 1er janvier »: the formats of iOS leave a plain 1.
    private func first(_ text: String) -> String {
        guard style.locale.language.languageCode == .french else { return text }
        return text.replacing(/\b1\b(?! ?er)/, with: "1er")
    }

    private func isThisYear(_ date: Date) -> Bool {
        calendar.isDate(date, equalTo: now, toGranularity: .year)
    }

    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
    }
}
