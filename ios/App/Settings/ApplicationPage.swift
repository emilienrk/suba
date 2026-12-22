import SubaUI
import SwiftUI

/// A5 adds the photos sent as they are, and A7 the dictation and the speed of the voice.
struct ApplicationPage: View {
    @AppStorage(Preferences.theme) private var theme = Preferences.Theme.system
    @AppStorage(Preferences.haptics) private var haptics = true

    var body: some View {
        Form {
            Section {
                Picker("Thème", selection: $theme) {
                    ForEach(Preferences.Theme.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                Toggle("Vibrations", isOn: $haptics)
            } footer: {
                Text("Une vibration légère marque la fin d’une réponse. La taille du texte suit celle de ton iPhone.")
            }
        }
        .settingsStyle()
        .navigationTitle("Application")
        .navigationBarTitleDisplayMode(.inline)
    }
}
