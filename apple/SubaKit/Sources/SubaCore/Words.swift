import Foundation

// What the server says in its own words, in those of the user.

extension APIError {
    /// What its code means, whatever was asked. `message` is in English: it is for the log.
    public var words: String {
        switch code {
        case .notFound: String(localized: "Il n’est plus sur le serveur.", bundle: .module)
        case .conflict: String(localized: "Ce n’est pas possible pour l’instant.", bundle: .module)
        case .tooLarge: String(localized: "C’est trop long pour le serveur.", bundle: .module)
        case .unavailable: String(localized: "Il manque une partie facultative au serveur.", bundle: .module)
        case .unreachable: String(localized: "Le service que ton serveur interroge ne répond pas. Réessaie plus tard.", bundle: .module)
        case .noSpace: String(localized: "Le serveur n’a plus de place.", bundle: .module)
        case .intercepted: String(localized: "Quelque chose, entre \(ThisDevice.the) et ton serveur, a répondu à sa place. Réessaie plus tard.", bundle: .module)
        case .busy: String(localized: "Le serveur a trop à faire. Réessaie dans un instant.", bundle: .module)
        case .clock: String(localized: "\(ThisDevice.the.capitalizedFirst) et le serveur n’ont pas la même heure. Règle celle qui est fausse.", bundle: .module)
        case .unauthorized, .signature, .expired, .unknownDevice:
            String(localized: "Le serveur ne reconnaît pas \(ThisDevice.this). S’il a été retiré, relie-le de nouveau.", bundle: .module)
        case .invalid: String(localized: "Le serveur n’accepte pas cette demande.", bundle: .module)
        case .unknown: String(localized: "Le serveur a eu un problème. Son journal dit lequel.", bundle: .module)
        }
    }
}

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

    /// Percent, as it counts now.
    public func used(at now: Date = .now) -> Double { isOver(at: now) ? 0 : used }

    /// What `used` leaves, once rounded: the two add up to 100 before the eyes of the user.
    public func left(at now: Date = .now) -> Int { max(0, 100 - Int(used(at: now).rounded())) }

    public func isLow(at now: Date = .now) -> Bool { used(at: now) > 85 }
}

extension Usage.Subscription {
    /// Why it has no window.
    public var silence: String {
        at == nil ? String(localized: "Pas encore de relevé", bundle: .module) : String(localized: "Aucune limite annoncée", bundle: .module)
    }

    /// Why its statement may be old, or missing.
    public var habit: String? { name == "claude" ? String(localized: "Claude ne dit son quota que pendant une réponse.", bundle: .module) : nil }
}

extension Backend {
    /// Before the server gives its own words, with `GET /backends`.
    public static func name(_ id: String) -> String {
        ["claude": "Claude", "codex": "Codex", "agy": "Antigravity"][id] ?? id
    }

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
    /// While the server does not list its voices: « Vivienne », of `fr-FR-VivienneMultilingualNeural`, and « Google Aoede », of
    /// `fr-FR-Chirp3-HD-Aoede`.
    public static func shortName(of id: String) -> String {
        if let found = id.wholeMatch(of: /[a-z]+-[A-Z]+-Chirp3-HD-(\w+)/) { return "Google \(found.1)" }
        guard let found = id.wholeMatch(of: /[a-z]+-(?:\w+-)+?(\w+?)(?:Multilingual)?Neural/) else { return id }
        return String(found.1)
    }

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

extension String {
    /// What the server tells the agent when the user answers a card, or about a message that another agent wrote, and the file
    /// name that a conversation born of a voice note has for a title.
    public var inUserWords: String {
        if let secret = prefixMatch(of: /\(The user gave the secret (\S+)\. It is in/) {
            return String(localized: "Secret \(String(secret.1)) enregistré", bundle: .module)
        }
        if self == "The user refused." { return String(localized: "Tu as refusé", bundle: .module) }
        if hasPrefix("The iPhone could not do it: ") { return String(localized: "L’iPhone n’a pas pu le faire", bundle: .module) }
        if hasPrefix("Done. The iPhone answered: ") { return String(localized: "L’iPhone a répondu", bundle: .module) }
        if let written = wholeMatch(of: /The message below was written by the agent (.+), and approved by the user\./) {
            return String(localized: "Écrit par \(String(written.1)), avec ton accord", bundle: .module)
        }
        if let done = prefixMatch(of: /\(The user marked the task "(.+)" as done, in the app\./) {
            return String(localized: "Fait : \(String(done.1))", bundle: .module)
        }
        if let undone = wholeMatch(of: /\(The user took that back, in the app: the task "(.+)" is not done\.\)/) {
            return String(localized: "Pas fait, finalement : \(String(undone.1))", bundle: .module)
        }
        let form = "Form filled in:"
        if hasPrefix(form) { return String(localized: "Formulaire rempli :", bundle: .module) + dropFirst(form.count) }
        guard let voice = wholeMatch(of: /Vocal (\d{4})-(\d\d)-(\d\d) (\d\d)h(\d\d)\.aac/)?.output,
              let date = Calendar(identifier: .gregorian).date(from: DateComponents(
                  year: Int(voice.1), month: Int(voice.2), day: Int(voice.3), hour: Int(voice.4), minute: Int(voice.5))) else { return self }
        let day = date.formatted(.dateTime.day().month(.abbreviated)), hour = date.formatted(date: .omitted, time: .shortened)
        return String(localized: "Vocal du \(day) à \(hour)", bundle: .module)
    }
}

extension Message {
    /// Its text, as the user reads it.
    public var words: String { kind == .event || id.hasSuffix("-answer") ? text.inUserWords : text }
}

extension Client {
    /// How a turn ended, when it is not by an answer.
    public func outcome(of answer: Message) -> String {
        let backend = backends.first { $0.name == answer.backend }
        switch answer.status {
        case .stopped: return String(localized: "Arrêté", bundle: .module)
        case .interrupted: return String(localized: "Coupé par un redémarrage du serveur", bundle: .module)
        default: break
        }
        return switch answer.failure {
        case .quota: String(localized: "Limite de \(backend?.label ?? Backend.name(answer.backend ?? "")) atteinte", bundle: .module)
        case .login where backend?.providers == true: String(localized: "Ce fournisseur refuse la connexion", bundle: .module)
        case .login: String(localized: "Ce moteur est déconnecté", bundle: .module)
        case .timeout: String(localized: "L’agent a mis trop de temps", bundle: .module)
        default: String(localized: "L’agent n’a pas pu répondre", bundle: .module)
        }
    }
}

extension NoAnswer {
    /// Shown out of the app, maybe on the lock screen: nothing that anyone wrote.
    @MainActor public func words(_ client: Client) -> String {
        switch self {
        case .notSent: return String(localized: "Ta demande n’est pas encore partie. Elle partira toute seule, et une notification te dira quand la réponse est là.", bundle: .module)
        case .refused: return String(localized: "Le serveur n’a pas voulu de ta demande. Ouvre la discussion pour réessayer.", bundle: .module)
        case .asks: return String(localized: "L’agent attend ta réponse. Ouvre Suba pour la lui donner.", bundle: .module)
        case .works: return String(localized: "L’agent travaille encore. Une notification te dira quand il aura fini.", bundle: .module)
        case .over(let answer):
            let comesBack = answer.retryAt == nil ? "" : String(localized: " : la réponse viendra toute seule", bundle: .module)
            return "\(client.outcome(of: answer))\(comesBack)."
        case .nothing: return String(localized: "Il n’y a aucune réponse à lire.", bundle: .module)
        case .wordless: return String(localized: "La réponse n’a pas de texte. Ouvre Suba pour la voir.", bundle: .module)
        case .locked: return String(localized: "Cette discussion est verrouillée. Ouvre Suba pour la lire.", bundle: .module)
        case .gone: return String(localized: "Ce que tu as choisi n’est plus sur le serveur. Modifie ton raccourci.", bundle: .module)
        }
    }
}

extension Conversation {
    /// Its title, as the user reads it.
    public var name: String { title.inUserWords }
}
