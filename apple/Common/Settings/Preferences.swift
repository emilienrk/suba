import SubaCore
import SwiftUI

/// The choices that stay on this iPhone. A view reads one with `@AppStorage(Preferences.…)`.
enum Preferences {
    static let theme = "theme"
    static let haptics = "haptics"
    /// The language of the dictation and of the voice notes: `fr_FR`, or empty for the iPhone's.
    static let dictationLanguage = "dictationLanguage"
    /// How fast an answer is read aloud: 1 is the normal speed.
    static let speechRate = "speechRate"
    /// The conversations born from a task or a webhook leave « Tous » for a filter of their own.
    static let automaticApart = "automaticApart"
    /// What an agent says between its actions shows in the conversation, and not only among its steps.
    static let asides = "asides"
    /// The list of conversations has a line for the last message of each one.
    static let lastMessages = "lastMessages"
    /// What the menu of the files says. See `FileChoices`.
    static let filesLayout = "filesLayout", filesOrder = "filesOrder", filesKind = "filesKind", filesAgent = "filesAgent",
               filesConversation = "filesConversation"
    /// By engine, the model that answers when none is chosen: the CLI only says it in its answers.
    static let usualModels = "usualModels"
    /// The choices of models that wait for a server able to keep them. See `Client.modelChoices`.
    static let models = Client.modelChoicesKey

    /// Where the app opens. See `Router.spot`. The tests give `discussions`, for the list, which the app itself never keeps.
    static let lastPlace = "lastPlace"

    /// Some of them are about a server.
    static func forgetServer() {
        UserDefaults.standard.removeObject(forKey: usualModels)
        for key in [lastPlace, models, filesLayout, filesOrder, filesKind, filesAgent, filesConversation] { UserDefaults.standard.removeObject(forKey: key) }
    }

    enum Theme: String, CaseIterable {
        case system, light, dark

        var name: LocalizedStringKey {
            switch self {
            case .system: "\(ThisDevice.name)"
            case .light: "Clair"
            case .dark: "Sombre"
            }
        }
    }

    static var hasHaptics: Bool { canVibrate && (UserDefaults.standard.object(forKey: haptics) as? Bool ?? true) }
    static var showsAsides: Bool { UserDefaults.standard.bool(forKey: asides) }
    static var speed: Double { UserDefaults.standard.object(forKey: speechRate) as? Double ?? 1 }
    static var dictationLocale: Locale {
        let chosen = UserDefaults.standard.string(forKey: dictationLanguage) ?? ""
        return chosen.isEmpty ? .current : Locale(identifier: chosen)
    }
}
