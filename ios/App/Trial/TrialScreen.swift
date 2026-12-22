import SwiftUI

/// The first screen of A1 only: a list of things to try.
struct TrialScreen: View {
    enum Page: String, Hashable { case long, samples, microphone, dictation, notification }

    // `-page long` opens a page at launch, for the tests and the screenshots.
    @State private var path = UserDefaults.standard.string(forKey: "page").flatMap(Page.init).map { [$0] } ?? []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section("Fluidité") {
                    NavigationLink("Discussion de 2 000 messages", value: Page.long)
                    NavigationLink("Toutes les mises en forme", value: Page.samples)
                }
                Section("Sondes") {
                    NavigationLink("Micro depuis le bouton Action", value: Page.microphone)
                    NavigationLink("Dictée en français", value: Page.dictation)
                    NavigationLink("Boutons d’une notification", value: Page.notification)
                }
            }
            .navigationTitle("Suba")
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .long: ChatScreen(conversation: Self.long).task { await startFromLaunch(Self.long) }
                case .samples: ChatScreen(conversation: Self.samples)
                case .microphone: MicrophoneProbeScreen()
                case .dictation: DictationProbeScreen()
                case .notification: NotificationProbeScreen()
                }
            }
        }
    }

    /// `-trial words` starts a trial without a finger.
    private func startFromLaunch(_ conversation: TrialConversation) async {
        guard let name = UserDefaults.standard.string(forKey: "trial"), let trial = TrialConversation.Trial(rawValue: name) else { return }
        try? await Task.sleep(for: .seconds(1.5))
        conversation.start(trial)
    }

    private static let long = TrialConversation(title: "Sauvegarde du homelab", history: TrialConversation.long())
    private static let samples = TrialConversation(title: "Mises en forme", history: TrialConversation.samples)
}
