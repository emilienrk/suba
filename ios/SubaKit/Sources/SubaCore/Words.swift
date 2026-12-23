import Foundation

// What the server says in its own words, in those of the user.

extension Usage.Window {
    /// « 5 heures », « Gemini, semaine »: the CLIs write « 5 h », « Gemini: weekly », « Go · week ».
    public var name: String {
        label.split(separator: /: | · |_(?=opus|sonnet|haiku)/).map { part in
            switch part.lowercased() {
            case "5 h", "5h", "five_hour": String(localized: "5 heures", bundle: .module)
            case "day", "daily", "1d": String(localized: "jour", bundle: .module)
            case "week", "weekly", "7d", "seven_day": String(localized: "semaine", bundle: .module)
            case "month", "monthly", "30d": String(localized: "mois", bundle: .module)
            default: String(part)
            }
        }
        .joined(separator: ", ").capitalizedFirst
    }

    /// Its date is over: what was used does not count any more.
    public func isOver(at now: Date = .now) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

extension Backend {
    public static func effortName(_ effort: String) -> String {
        switch effort {
        case "none": String(localized: "Aucun", bundle: .module)
        case "low": String(localized: "Léger", bundle: .module)
        case "medium": String(localized: "Moyen", bundle: .module)
        case "high": String(localized: "Élevé", bundle: .module)
        case "xhigh": String(localized: "Très élevé", bundle: .module)
        case "max": String(localized: "Maximum", bundle: .module)
        default: effort
        }
    }
}

extension ServerVoice {
    /// « Vivienne », of « Microsoft VivienneMultilingual Online (Natural) - French (France) », and « Google Aoede, voix féminine », of
    /// « Google Aoede (female) ». Another name stays as it is.
    public var shortName: String {
        if let found = name.wholeMatch(of: /(Google \w+) \((female|male)\)/) {
            return found.2 == "female" ? String(localized: "\(String(found.1)), voix féminine", bundle: .module)
                : String(localized: "\(String(found.1)), voix masculine", bundle: .module)
        }
        guard let found = name.wholeMatch(of: /Microsoft (\w+?)(Multilingual)? Online \(Natural\).*/) else { return name }
        return found.2 == nil ? String(found.1) : String(localized: "\(String(found.1)), toutes les langues", bundle: .module)
    }
}
