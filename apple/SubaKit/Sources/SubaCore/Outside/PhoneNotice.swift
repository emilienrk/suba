import Foundation

/// What the iPhone is asked for, in the words of a notification. It may be read later: its dates are whole, never « demain ».
extension Block.PhoneRequest {
    /// A button of the notification is enough. iOS gives the position, the reminders and the calendar to read to the app on the
    /// screen.
    public var isDoneWithoutOpening: Bool { !isReading && action != .location && action != .unknown }

    public var summary: String {
        switch action {
        case .addReminder: String(localized: "Ajouter le rappel « \(title) » ?", bundle: .module)
        case .changeReminder: String(localized: "Modifier le rappel « \(title) » ?", bundle: .module)
        case .completeReminder: String(localized: "Cocher le rappel « \(title) » ?", bundle: .module)
        case .deleteReminder: String(localized: "Supprimer le rappel « \(title) » ?", bundle: .module)
        case .addEvent: String(localized: "Ajouter « \(title) » à ton calendrier ?", bundle: .module)
        case .listReminders: String(localized: "Lire tes rappels", bundle: .module)
        case .listEvents: String(localized: "Lire ton calendrier", bundle: .module)
        case .location: String(localized: "Donner ta position ?", bundle: .module)
        case .unknown: String(localized: "Un agent demande quelque chose à ton iPhone.", bundle: .module)
        }
    }

    /// « jeudi 24 décembre à 18:00 · Courses ». Empty when there is nothing to add.
    public var line: String {
        [newTitle ?? "", when, repetition() ?? "", list, place, notes].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var when: String {
        guard let starts else { return start }
        let day = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide), hour = Date.FormatStyle.dateTime.hour().minute()
        func words(_ moment: Moment) -> String { moment.date.formatted(moment.hasTime ? day.hour().minute() : day) }
        guard let ends, ends != starts else { return words(starts) }
        let isOneDay = starts.hasTime && ends.hasTime && Calendar.current.isDate(starts.date, inSameDayAs: ends.date)
        return "\(words(starts)) – \(isOneDay ? ends.date.formatted(hour) : words(ends))"
    }
}
