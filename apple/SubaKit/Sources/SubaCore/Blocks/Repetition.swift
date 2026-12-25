import Foundation

/// How a reminder of the iPhone comes back: the part of an iCalendar rule that the server lets through.
public struct Repetition: Equatable, Sendable {
    public enum Frequency: String, Sendable { case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }

    /// By the numbers of EventKit and of `Calendar`, from 1.
    private static let days = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    public var frequency: Frequency
    public var interval: Int
    /// 1 is Sunday.
    public var weekdays: [Int]
    /// The last day.
    public var until: Date?

    public init(_ frequency: Frequency, every interval: Int = 1, on weekdays: [Int] = [], until: Date? = nil) {
        (self.frequency, self.interval, self.weekdays, self.until) = (frequency, interval, weekdays, until)
    }

    /// `FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH;UNTIL=20270131`
    public init?(_ rule: String) {
        var parts: [Substring: Substring] = [:]
        for part in rule.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, parts.updateValue(pair[1], forKey: pair[0]) == nil else { return nil }
        }
        guard let frequency = parts.removeValue(forKey: "FREQ").flatMap({ Frequency(rawValue: String($0)) }) else { return nil }
        self.init(frequency)
        if let interval = parts.removeValue(forKey: "INTERVAL") {
            guard let interval = Int(interval), interval > 0 else { return nil }
            self.interval = interval
        }
        if let days = parts.removeValue(forKey: "BYDAY") {
            let numbers = days.split(separator: ",").map { Self.days.firstIndex(of: String($0)) }
            guard !numbers.isEmpty, !numbers.contains(nil) else { return nil }
            weekdays = numbers.compactMap { $0.map { $0 + 1 } }
        }
        if let until = parts.removeValue(forKey: "UNTIL") {
            guard until.count == 8, let day = Moment("\(until.prefix(4))-\(until.dropFirst(4).prefix(2))-\(until.suffix(2))") else { return nil }
            self.until = day.date
        }
        guard parts.isEmpty else { return nil }  // never less than what the card would have to say
    }

    public var rule: String {
        var parts = ["FREQ=\(frequency.rawValue)"]
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        if !weekdays.isEmpty { parts.append("BYDAY=\(weekdays.map { Self.days[$0 - 1] }.joined(separator: ","))") }
        if let until { parts.append("UNTIL=\(Moment.day(until).filter(\.isNumber))") }
        return parts.joined(separator: ";")
    }

    /// « toutes les 2 semaines, lundi et jeudi, jusqu'au 31 janvier »
    public func words(_ words: DateWords = DateWords()) -> String {
        var parts = [often]
        if !weekdays.isEmpty {
            let names = words.calendar.weekdaySymbols
            parts.append(weekdays.map { names[$0 - 1] }.formatted(.list(type: .and).locale(words.calendar.locale ?? .current)))
        }
        if let until { parts.append(String(localized: "jusqu'au \(words.short(until))", bundle: .module)) }
        return parts.joined(separator: ", ")
    }

    private var often: String {
        switch frequency {
        case .daily: interval == 1 ? String(localized: "tous les jours", bundle: .module) : String(localized: "tous les \(interval) jours", bundle: .module)
        case .weekly: interval == 1 ? String(localized: "toutes les semaines", bundle: .module) : String(localized: "toutes les \(interval) semaines", bundle: .module)
        case .monthly: interval == 1 ? String(localized: "tous les mois", bundle: .module) : String(localized: "tous les \(interval) mois", bundle: .module)
        case .yearly: interval == 1 ? String(localized: "tous les ans", bundle: .module) : String(localized: "tous les \(interval) ans", bundle: .module)
        }
    }
}
