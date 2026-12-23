import Foundation

/// What the iPhone is asked for, in words. The user agrees to exactly this.
extension Block.PhoneRequest {
    /// It changes something, or says where the user is: it needs their agreement each time.
    public var needsAgreement: Bool { action != .listReminders && action != .listEvents }
    /// A button of the notification is enough. iOS gives the position, the reminders and the calendar to read to the app on the
    /// screen.
    public var isDoneWithoutOpening: Bool { action == .addReminder || action == .addEvent }

    public var summary: String {
        switch action {
        case .addReminder: String(localized: "Ajouter le rappel « \(title) » ?")
        case .addEvent: String(localized: "Ajouter « \(title) » à ton calendrier ?")
        case .listReminders: String(localized: "Lire tes rappels")
        case .listEvents: String(localized: "Lire ton calendrier")
        case .location: String(localized: "Donner ta position ?")
        case .unknown: String(localized: "Un agent demande quelque chose à ton iPhone.")
        }
    }

    /// « jeudi 24 décembre à 18:00 · Courses ». Empty when there is nothing to add.
    public var details: String {
        [when, list, place, notes].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var when: String {
        guard let first = Self.date(start) else { return start }
        let day = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide), hour = Date.FormatStyle.dateTime.hour().minute()
        let from = first.hasTime ? first.date.formatted(day.hour().minute()) : first.date.formatted(day)
        guard let last = Self.date(end) else { return from }
        if first.hasTime, last.hasTime, Calendar.current.isDate(first.date, inSameDayAs: last.date) {
            return "\(from) – \(last.date.formatted(hour))"
        }
        return "\(from) – \(last.hasTime ? last.date.formatted(day.hour().minute()) : last.date.formatted(day))"
    }

    /// The agent writes `2026-12-24T18:00`, sometimes with seconds or a time zone, or only a day. Without a zone, it is the
    /// iPhone's. Null when it cannot be read.
    public static func date(_ text: String) -> (date: Date, hasTime: Bool)? {
        guard let found = text.wholeMatch(
            of: /(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(?:(Z)|([+-])(\d{2}):?(\d{2}))?)?/) else { return nil }
        var parts = DateComponents(year: Int(found.1), month: Int(found.2), day: Int(found.3))
        parts.hour = found.4.flatMap { Int($0) }
        parts.minute = found.5.flatMap { Int($0) }
        parts.second = found.6.flatMap { Int($0) }
        let calendar = Calendar(identifier: .gregorian)
        guard parts.isValidDate(in: calendar) else { return nil }  // before the zone: with GMT, it always says no
        if found.7 != nil {
            parts.timeZone = .gmt
        } else if let sign = found.8, let hours = found.9.flatMap({ Int($0) }), let minutes = found.10.flatMap({ Int($0) }) {
            parts.timeZone = TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (hours * 3_600 + minutes * 60))
        }
        return calendar.date(from: parts).map { ($0, found.4 != nil) }
    }
}
