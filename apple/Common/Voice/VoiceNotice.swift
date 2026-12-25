import SubaCore
import SubaUI
import SwiftUI

/// What the microphone has to say, above the field, for a moment.
struct VoiceNotice: View {
    let voice: VoiceInput
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let download = Voice.shared.dictation.download, voice.isDictating {
            HStack(spacing: 10) {
                Text("La dictée se télécharge, une seule fois")
                ProgressView(download).labelsHidden().frame(width: 80)
            }
            .modifier(Card())
        } else if let notice = voice.notice {
            HStack(spacing: 10) {
                Text(Self.words(notice))
                if notice == .microphoneRefused {
                    Button("Réglages") { if let url = URL(string: Voice.microphoneSettings) { openURL(url) } }
                        .fontWeight(.semibold)
                        .tint(Palette.link)
                }
            }
            .modifier(Card())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("voice-notice")
            .task(id: notice) {
                AccessibilityNotification.Announcement(String(localized: Self.words(notice))).post()
                guard (try? await Task.sleep(for: .seconds(notice == .microphoneRefused ? 10 : 4))) != nil else { return }
                voice.notice = nil
            }
        }
    }

    private struct Card: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.footnote)
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
        }
    }

    private static func words(_ notice: VoiceInput.Notice) -> LocalizedStringResource {
        switch notice {
        case .holdToRecord: Voice.nothingRecorded
        case .microphoneRefused: "Suba n’a pas accès au micro."
        case .dictationUnavailable: "\(ThisDevice.this.capitalizedFirst) n’a pas la dictée dans ta langue : enregistre un vocal."
        case .busy: "Le micro est déjà pris."
        case .failed: "Ça n’a pas marché. Un vocal déjà enregistré n’est pas perdu."
        case .failedIncognito: "Ça n’a pas marché. Réessaie."
        case .lost: "Ton vocal n’est pas parti. En incognito, il n’est pas gardé."
        case .leftAsWords: "Ton vocal n’est pas parti. Ses mots sont dans le champ."
        }
    }
}
