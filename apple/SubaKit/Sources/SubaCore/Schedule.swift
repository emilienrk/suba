import Foundation

/// When a task runs, in the terms of the screen.
public enum Schedule: Equatable, Sendable {
    public struct Time: Hashable, Comparable, Sendable {
        public var hour: Int
        public var minute: Int

        public init(_ hour: Int, _ minute: Int = 0) {
            self.hour = hour
            self.minute = minute
        }

        public static func < (one: Time, other: Time) -> Bool { (one.hour, one.minute) < (other.hour, other.minute) }
    }

    public enum Days: Equatable, Sendable {
        case every
        /// 0 is Sunday.
        case week(Set<Int>)
        case month(Set<Int>)
    }

    public enum Moments: Equatable, Sendable {
        case at([Time])
        case hourly(every: Int, minute: Int)
        case hours(ClosedRange<Int>, minute: Int)
        case minutes(every: Int)
    }

    case onDemand
    case once(Date)
    case regular(Days, Moments)
    /// What cron can say, and this screen cannot.
    case other(String)

    /// `zone` is the one of a date that does not say its own.
    public init(_ text: String, zone: TimeZone = .current) {
        if text == Self.onDemand.text { self = .onDemand; return }
        if let date = Self.date(text, zone) { self = .once(date) } else { self = Self.regular(text) ?? .other(text) }
    }

    /// As the server takes it.
    public var text: String {
        switch self {
        case .onDemand: "@ondemand"
        case .once(let date): date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current))
        case .regular(let days, let moments): "\(Self.text(moments)) \(Self.text(days))"
        case .other(let text): text
        }
    }

    private static func text(_ moments: Moments) -> String {
        switch moments {
        case .at(let times): "\(list(times.map(\.minute))) \(list(times.map(\.hour)))"
        case .hourly(1, let minute): "\(minute) *"
        case .hourly(let every, let minute): "\(minute) */\(every)"
        case .hours(let hours, let minute): "\(minute) \(hours.lowerBound)-\(hours.upperBound)"
        case .minutes(let every): "*/\(every) *"
        }
    }

    private static func text(_ days: Days) -> String {
        switch days {
        case .every: "* * *"
        case .week(let days): "* * \(list(Array(days)))"
        case .month(let days): "\(list(Array(days))) * *"
        }
    }

    private static func list(_ numbers: [Int]) -> String { Set(numbers).sorted().map(String.init).joined(separator: ",") }

    // MARK: Reading

    private static func date(_ text: String, _ zone: TimeZone) -> Date? {
        guard let found = text.wholeMatch(of: /\s*(\d{4}-\d\d-\d\d)(?:[T ](\d\d:\d\d)(:\d\d)?(?:\.\d+)?(Z|[+-]\d\d:\d\d)?)?\s*/) else { return nil }
        let whole = "\(found.1)T\(found.2 ?? "00:00")\(found.3 ?? ":00")"
        if let offset = found.4 { return try? Date(whole + offset, strategy: .iso8601) }
        return try? Date(whole, strategy: Date.ISO8601FormatStyle(timeZone: zone).year().month().day().time(includingFractionalSeconds: false))
    }

    private static let aliases = ["@hourly": "0 * * * *", "@daily": "0 0 * * *", "@weekly": "0 0 * * 0", "@monthly": "0 0 1 * *"]
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    private static func regular(_ text: String) -> Schedule? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        let fields = (aliases[text] ?? text).split(whereSeparator: \.isWhitespace)
        guard fields.count == 5, let minutes = numbers(fields[0], 0...59), let hours = numbers(fields[1], 0...23),
              let monthDays = numbers(fields[2], 1...31), fields[3] == "*", let weekdays = numbers(fields[4], 0...7, names: weekdays),
              // When both are restricted, cron takes either one.
              fields[2].hasPrefix("*") || fields[4].hasPrefix("*"), let moments = moments(minutes.sorted(), hours.sorted()) else { return nil }
        let weekDays = Set(weekdays.map { $0 % 7 })
        return switch (monthDays.count == 31, weekDays.count == 7) {
        case (true, true): .regular(.every, moments)
        case (true, false): .regular(.week(weekDays), moments)
        case (false, true): monthDays.count > 4 ? nil : .regular(.month(monthDays), moments)
        case (false, false): nil
        }
    }

    private static func moments(_ minutes: [Int], _ hours: [Int]) -> Moments? {
        guard minutes.count == 1 else {
            return hours.count == 24 ? step(minutes, of: 60).map { .minutes(every: $0) } : nil
        }
        if let every = step(hours, of: 24), hours.count > 2 { return .hourly(every: every, minute: minutes[0]) }
        if hours.count <= 4 { return .at(hours.map { Time($0, minutes[0]) }) }
        return hours.last! - hours[0] == hours.count - 1 ? .hours(hours[0]...hours.last!, minute: minutes[0]) : nil
    }

    /// Of numbers at the same distance from one another, all around the hour or the day.
    private static func step(_ numbers: [Int], of whole: Int) -> Int? {
        let step = whole / numbers.count
        return whole % numbers.count == 0 && numbers.enumerated().allSatisfy { $0.element == $0.offset * step } ? step : nil
    }

    /// A field of cron, with the same rules as the server.
    private static func numbers(_ field: Substring, _ range: ClosedRange<Int>, names: [String] = []) -> Set<Int>? {
        var found = Set<Int>()
        for item in field.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let ends = parts[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                .map { names.firstIndex(of: String($0)) ?? Int($0) }
            guard let step = parts.count == 2 ? Int(parts[1]) : 1, step > 0 else { return nil }
            var (low, high) = (range.lowerBound, range.upperBound)
            if parts[0] != "*" {
                guard let first = ends[0] else { return nil }
                low = first
                if ends.count == 2 {
                    guard let last = ends[1] else { return nil }
                    high = names.isEmpty || last > 0 ? last : 7  // fri-sun
                } else if parts.count == 1 {
                    high = first
                }
            }
            guard range.contains(low), range.contains(high), low <= high else { return nil }
            found.formUnion(stride(from: low, through: high, by: step))
        }
        return found
    }
}

// MARK: Words

extension Schedule {
    /// « Tous les jours à 8 h », « Du lundi au vendredi à 8 h 30 », « Toutes les 6 h ».
    public func words(locale: Locale = .current) -> String {
        switch self {
        case .onDemand: return String(localized: "À la demande", bundle: .module)
        case .once(let date): return String(localized: "Une fois, \(date.moment(locale: locale))", bundle: .module)
        case .other(let text): return String(localized: "Horaire cron « \(text) »", bundle: .module)
        case .regular(let days, let moments):
            let often: String
            switch moments {
            case .at(let times):
                let words = times.map(\.words).formatted(.list(type: .and).locale(locale))
                return String(localized: "\(Self.words(days, locale)) à \(words)", bundle: .module)
            case .hourly(1, 0): often = String(localized: "toutes les heures", bundle: .module)
            case .hourly(1, let minute): often = String(localized: "toutes les heures, à la minute \(minute)", bundle: .module)
            case .hourly(let every, 0): often = String(localized: "toutes les \(every) h", bundle: .module)
            case .hourly(let every, let minute): often = String(localized: "toutes les \(every) h, à la minute \(minute)", bundle: .module)
            case .hours(let hours, let minute):
                let (first, last) = (Time(hours.lowerBound, minute).words, Time(hours.upperBound, minute).words)
                often = String(localized: "toutes les heures de \(first) à \(last)", bundle: .module)
            case .minutes(let every): often = String(localized: "toutes les \(every) min", bundle: .module)
            }
            return days == .every ? often.capitalizedFirst : "\(Self.words(days, locale)), \(often)"
        }
    }

    private static func words(_ days: Days, _ locale: Locale) -> String {
        switch days {
        case .every: return String(localized: "Tous les jours", bundle: .module)
        case .week([1, 2, 3, 4, 5]): return String(localized: "Du lundi au vendredi", bundle: .module)
        case .week([0, 6]): return String(localized: "Le week-end", bundle: .module)
        case .week(let days):
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            // From Monday.
            return days.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { calendar.weekdaySymbols[$0] }
                .formatted(.list(type: .and).locale(locale)).capitalizedFirst
        case .month(let days):
            let words = days.sorted().map { $0 == 1 ? String(localized: "le 1er", bundle: .module) : String(localized: "le \($0)", bundle: .module) }
                .formatted(.list(type: .and).locale(locale))
            return String(localized: "\(words) du mois", bundle: .module).capitalizedFirst
        }
    }
}

extension Schedule.Time {
    /// « 8 h », « 8 h 05 ».
    public var words: String {
        minute == 0 ? String(localized: "\(hour) h", bundle: .module)
            : String(localized: "\(hour) h \(minute.formatted(.number.precision(.integerLength(2))))", bundle: .module)
    }
}

extension Date {
    /// « à 17 h », « demain à 8 h », « jeudi à 9 h 30 », « le 1er janvier »: after « repart », « envoyé »…
    public func moment(from now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: self), time = Schedule.Time(parts.hour ?? 0, parts.minute ?? 0).words
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: self)).day ?? 0
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch days {
        case 0: return String(localized: "à \(time)", bundle: .module)
        case 1: return String(localized: "demain à \(time)", bundle: .module)
        case -1: return String(localized: "hier à \(time)", bundle: .module)
        case -6...6: return String(localized: "\(formatted(style.weekday(.wide))) à \(time)", bundle: .module)
        default:
            style = style.day().month(.wide)
            var words = formatted(abs(days) < 300 ? style : style.year())
            if locale.language.languageCode == .french, words.hasPrefix("1 ") { words = "1er" + words.dropFirst() }
            return String(localized: "le \(words)", bundle: .module)
        }
    }

    /// The same with the fewest letters: « 17 h » less than a day away, then « jeu. », then « 14 janv. ».
    public func briefMoment(from now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: self), days = abs(timeIntervalSince(now)) / 86_400
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if days < 1 { return Schedule.Time(parts.hour ?? 0, parts.minute ?? 0).words }
        return formatted(days < 6 ? style.weekday(.abbreviated) : style.day().month(.abbreviated))
    }
}

extension String {
    public var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Changing it

/// What the screen that changes a schedule edits.
public struct ScheduleForm: Equatable, Sendable {
    public enum Kind: CaseIterable, Sendable { case onDemand, once, daily, weekly, monthly, hourly, cron }

    public var kind = Kind.daily
    public var time = Schedule.Time(8)
    /// 0 is Sunday.
    public var weekdays: Set<Int> = [1]
    public var day = 1
    public var every = 6
    public var date = Date.now.addingTimeInterval(3600)
    public var cron: String

    public init(_ text: String) {
        let schedule = Schedule(text)
        cron = schedule.isCron ? text : ""
        switch schedule {
        case .onDemand: kind = .onDemand
        case .once(let date): (kind, self.date) = (.once, date)
        case .regular(let days, .at(let times)) where times.count == 1:
            time = times[0]
            switch days {
            case .every: kind = .daily
            case .week(let days): (kind, weekdays) = (.weekly, days)
            case .month(let days) where days.count == 1: (kind, day) = (.monthly, days.first ?? 1)
            case .month: kind = .cron
            }
        case .regular(.every, .hourly(let every, 0)): (kind, self.every) = (.hourly, every)
        default: kind = .cron
        }
    }

    public var schedule: Schedule {
        switch kind {
        case .onDemand: .onDemand
        case .once: .once(date)
        case .daily: .regular(.every, .at([time]))
        case .weekly: .regular(weekdays.count == 7 ? .every : .week(weekdays), .at([time]))
        case .monthly: .regular(.month([day]), .at([time]))
        case .hourly: .regular(.every, .hourly(every: every, minute: 0))
        case .cron: Schedule(cron)
        }
    }

    public var isComplete: Bool {
        switch kind {
        case .once: date > .now
        case .weekly: !weekdays.isEmpty
        case .cron: cron.split(whereSeparator: \.isWhitespace).count == 5 || cron.hasPrefix("@")
        default: true
        }
    }
}

extension Schedule {
    fileprivate var isCron: Bool {
        switch self {
        case .onDemand, .once: false
        case .regular, .other: true
        }
    }
}
