import Speech
import SubaCore
import SubaUI
import SwiftUI

struct ApplicationPage: View {
    @AppStorage(Preferences.theme) private var theme = Preferences.Theme.system
    @AppStorage(Preferences.haptics) private var haptics = true
    @AppStorage(Preferences.asides) private var asides = false
    @AppStorage(Preferences.lastMessages) private var showsLast = false
    @AppStorage(Preferences.dictationLanguage) private var language = ""
    @AppStorage(Preferences.speechRate) private var rate = 1.0
    @AppStorage(SharedFolder.originalPhotos, store: SharedFolder.choices) private var originals = false
    @State private var languages: [Locale] = []

    private static let rates = [0.75, 1, 1.25, 1.5, 1.75, 2]

    var body: some View {
        SettingsForm {
            Section {
                Picker("Thème", selection: $theme) {
                    ForEach(Preferences.Theme.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                if Preferences.canVibrate { Toggle("Vibrations", isOn: $haptics) }
            } footer: {
                if Preferences.canVibrate {
                    Text("Une vibration légère marque la fin d’une réponse. La taille du texte suit celle de ton iPhone.").foregroundStyle(Palette.muted)
                }
            }
            Section {
                #if os(iOS)
                Toggle("Dernier message dans la liste", isOn: $showsLast)
                #endif
                Toggle("Messages intermédiaires", isOn: $asides)
            }
            Section("Voix") {
                Picker("Langue de la dictée", selection: $language) {
                    Text(ThisDevice.name).tag("")
                    ForEach(languages, id: \.identifier) { Text(Self.name($0)).tag($0.identifier) }
                }
                Picker("Vitesse de lecture", selection: $rate) {
                    ForEach(Self.rates, id: \.self) { Text("× \($0, format: .number)").tag($0) }
                }
            }
            Section {
                Toggle("Photos et vidéos en original", isOn: $originals)
            } footer: {
                Text("Sinon, elles sont allégées avant l’envoi : 2 048 pixels pour une photo, 1080p pour une vidéo.").foregroundStyle(Palette.muted)
            }
        }
        .navigationTitle("Application")
        .inlineTitle()
        .task {
            var known = await SpeechTranscriber.supportedLocales
            // Its choice stays in the list, even when iOS does not give it any more.
            if !language.isEmpty, !known.contains(where: { $0.identifier == language }) { known.append(Locale(identifier: language)) }
            languages = known.sorted { Self.name($0).localizedStandardCompare(Self.name($1)) == .orderedAscending }
        }
    }

    private static func name(_ language: Locale) -> String {
        (Locale.current.localizedString(forIdentifier: language.identifier) ?? language.identifier).capitalizedFirst
    }
}
