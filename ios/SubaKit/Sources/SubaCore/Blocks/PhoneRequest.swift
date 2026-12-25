import Foundation

extension BlockAnswer {
    /// What the agent is told when iOS keeps the app away from the reminders, the calendar or the location. The card knows
    /// it, and leads to the settings of iOS.
    public static let notAllowed = error("iOS does not let the app use this. Only the user can change it, in the settings of iOS.")
}

/// What an agent asked of the iPhone, read once for the card and for what is then done: they cannot differ.
extension Block.PhoneRequest {
    /// It needs no approval, and leaves a line instead of a card.
    public var isReading: Bool { action == .listReminders || action == .listEvents }

    public var starts: Moment? { Moment(start) }

    public var stopsRepeating: Bool { `repeat` == "none" }

    /// As it was written, when it is not a rule: the user has to see what would be tried.
    func repetition(_ words: DateWords = DateWords()) -> String? {
        guard let rule = `repeat`, !rule.isEmpty else { return nil }
        if stopsRepeating { return String(localized: "ne se répète plus", bundle: .module) }
        return Repetition(rule)?.words(words) ?? "«\u{A0}\(rule)\u{A0}»"
    }

    /// An event without an end lasts an hour, or its whole day.
    public var ends: Moment? {
        guard let starts else { return Moment(end) }
        if let ends = Moment(end), ends.date >= starts.date { return ends }
        return action == .addEvent ? Moment(starts.hasTime ? starts.date.addingTimeInterval(3600) : starts.date, hasTime: starts.hasTime) : nil
    }

    public var heading: String {
        if action == .location { return String(localized: "Ta position", bundle: .module) }
        return title.isEmpty ? String(localized: "Sans titre", bundle: .module) : title
    }

    /// All that will be done, line by line.
    public func details(_ words: DateWords = DateWords()) -> [String] {
        var lines: [String] = []
        switch action {
        case .addReminder:
            lines.append(when(words).map { String(localized: "Rappel, \($0)", bundle: .module) }
                ?? String(localized: "Rappel sans date", bundle: .module))
            if let repetition = repetition(words) { lines.append(repetition.capitalizedFirst) }
            lines.append(list.isEmpty ? String(localized: "Dans ta liste par défaut", bundle: .module)
                : String(localized: "Dans la liste «\u{A0}\(list)\u{A0}»", bundle: .module))
        case .changeReminder:
            if let newTitle, !newTitle.isEmpty { lines.append(String(localized: "Nouveau titre\u{A0}: \(newTitle)", bundle: .module)) }
            if let when = when(words) { lines.append(String(localized: "Rappel, \(when)", bundle: .module)) }
            if let repetition = repetition(words) { lines.append(repetition.capitalizedFirst) }
            if !list.isEmpty { lines.append(String(localized: "Dans la liste «\u{A0}\(list)\u{A0}»", bundle: .module)) }
        case .completeReminder, .deleteReminder:
            lines.append(String(localized: "Dans l'app Rappels", bundle: .module))
            return lines  // the rest would not be done
        case .addEvent:
            lines.append(when(words).map { String(localized: "Événement, \($0)", bundle: .module) }
                ?? String(localized: "Événement sans date", bundle: .module))
            lines.append(list.isEmpty ? String(localized: "Dans ton calendrier par défaut", bundle: .module)
                : String(localized: "Dans le calendrier «\u{A0}\(list)\u{A0}»", bundle: .module))
        case .location:
            lines.append(String(localized: "Ton agent la reçoit une fois, puis plus rien.", bundle: .module))
        case .listReminders, .listEvents, .unknown:
            break
        }
        if !place.isEmpty { lines.append(String(localized: "Lieu\u{A0}: \(place)", bundle: .module)) }
        if !notes.isEmpty { lines.append(notes) }
        return lines
    }

    private func when(_ words: DateWords) -> String? {
        // As it was written, when it is not a date: the user has to see what would be tried.
        guard let starts else { return start.isEmpty ? nil : "«\u{A0}\(start)\u{A0}»" }
        guard action == .addEvent, let ends else { return words.at(starts) }
        return words.between(starts, ends)
    }

    /// The line that a reading leaves: « A lu ton calendrier, du 22 au 29 décembre ».
    public func reading(_ answer: BlockAnswer?, isOpen: Bool, _ words: DateWords = DateWords()) -> String {
        let name = list.isEmpty ? "" : " «\u{A0}\(list)\u{A0}»"
        let source = action == .listEvents ? String(localized: "ton calendrier\(name)", bundle: .module)
            : String(localized: "tes rappels\(name)", bundle: .module)
        var (starts, ends) = (starts, ends)
        if case .result(let result) = answer {  // without dates, the iPhone chose them
            (starts, ends) = (result["from"]?.string.flatMap { Moment($0) } ?? starts, result["to"]?.string.flatMap { Moment($0) } ?? ends)
        }
        let period: String? = switch (starts, ends) {
        case (let start?, let end?): words.days(start, end)
        case (let start?, nil): String(localized: "à partir du \(words.short(start.date))", bundle: .module)
        case (nil, let end?): String(localized: "jusqu'au \(words.short(end.date))", bundle: .module)
        case (nil, nil): nil
        }
        let what = period.map { "\(source), \($0)" } ?? source
        return switch answer {
        case .result: String(localized: "A lu \(what)", bundle: .module)
        case nil where isOpen: String(localized: "Lit \(what)", bundle: .module)
        default: String(localized: "N'a pas pu lire \(what)", bundle: .module)
        }
    }

    /// What the card says once it is closed. `list` and `address` are what the iPhone may put in its result.
    public func outcome(_ answer: BlockAnswer?) -> String {
        switch answer {
        case .result(let result):
            let name = result["list"]?.string ?? ""
            switch action {
            case .addReminder:
                return name.isEmpty ? String(localized: "Ajouté dans Rappels.", bundle: .module)
                    : String(localized: "Ajouté dans Rappels, liste «\u{A0}\(name)\u{A0}».", bundle: .module)
            case .changeReminder: return String(localized: "Modifié dans Rappels.", bundle: .module)
            case .completeReminder: return String(localized: "Coché dans Rappels.", bundle: .module)
            case .deleteReminder: return String(localized: "Supprimé de Rappels.", bundle: .module)
            case .addEvent:
                return name.isEmpty ? String(localized: "Ajouté dans Calendrier.", bundle: .module)
                    : String(localized: "Ajouté dans Calendrier, «\u{A0}\(name)\u{A0}».", bundle: .module)
            default:
                guard let address = result["address"]?.string, !address.isEmpty else {
                    return String(localized: "Position donnée.", bundle: .module)
                }
                return String(localized: "Position donnée\u{A0}: \(address)", bundle: .module)
            }
        case .refused:
            return switch action {
            case .addReminder: String(localized: "Pas de rappel.", bundle: .module)
            case .changeReminder, .completeReminder, .deleteReminder: String(localized: "Rien n'a changé.", bundle: .module)
            case .addEvent: String(localized: "Pas d'événement.", bundle: .module)
            default: String(localized: "Position gardée pour toi.", bundle: .module)
            }
        case .notAllowed:
            return switch action {
            case .addReminder, .changeReminder, .completeReminder, .deleteReminder, .listReminders: String(localized: "iOS n'autorise pas Suba à utiliser Rappels.", bundle: .module)
            case .addEvent, .listEvents: String(localized: "iOS n'autorise pas Suba à utiliser Calendrier.", bundle: .module)
            default: String(localized: "iOS n'autorise pas Suba à connaître ta position.", bundle: .module)
            }
        case nil: return String(localized: "Sans réponse", bundle: .module)
        default: return String(localized: "L'iPhone n'a pas pu le faire.", bundle: .module)
        }
    }
}
