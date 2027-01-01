import SubaCore
import SubaUI
import SwiftUI

/// How a turn ended, when it is not by an answer, and what can be done about it.
struct OutcomeView: View {
    let row: MessageRow
    let model: ChatModel
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The largest texts do not fit side by side.
    private var line: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 24))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isLimit ? Palette.text : row.message.status == .failed ? Palette.danger : Palette.muted)
            if isLimit {
                Text(row.message.retryAt == nil ? "Ton message est gardé. Relance-le quand la limite sera passée." : "Ton message est gardé, et la réponse viendra toute seule.")
                    .font(.subheadline).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let date = row.message.retryAt {
                line {
                    Text("Reprend à \(date, format: .dateTime.hour().minute())").font(.subheadline).foregroundStyle(Palette.muted)
                    button("Annuler", color: Palette.danger, action: model.stop)
                }
                .padding(.vertical, (24 - Touch.size) / 2)
            }
            if isLimit {
                // Without a time, only the engine may say when.
                if row.message.retryAt == nil, let error = row.message.error, !error.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(Palette.muted).lineLimit(3).textSelection(.enabled)
                }
            } else if row.message.status == .failed, let error = row.message.error, !error.isEmpty {
                DisclosureGroup {
                    Text(error).font(.footnote.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                } label: {
                    Text("Message du moteur").multilineTextAlignment(.leading)
                }
                .font(.footnote)
                .tint(Palette.muted)
                .foregroundStyle(Palette.muted)
            }
            if row.message.kind != .copy { buttons.padding(.vertical, (32 - Touch.size) / 2) }  // only the original can run again
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .padding(.top, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outcome")
    }

    @ViewBuilder private var buttons: some View {
        let message = row.message
        switch message.status {
        case .stopped, .interrupted:
            if model.lastAnswer == row.id { button("Reprendre") { model.resume(row) } }
        case .failed where message.failure == .quota:
            VStack(alignment: .leading, spacing: 0) {
                // Without a time, nothing else would bring this turn back.
                if message.retryAt == nil { button("Relancer") { model.retry(row) } }
                ForEach(model.client.backends.filter { $0.isReady && $0.name != message.backend }) { other in
                    button("Continuer avec \(other.label)") { model.retry(row, with: other.name) }
                }
            }
        case .failed where message.failure == .login:
            line {
                button("Reconnecter") { model.reconnecting = row }
                // It may have been signed in from somewhere else.
                button("Relancer") { model.retry(row) }
            }
        default: button("Relancer") { model.retry(row) }
        }
    }

    private func button(_ title: LocalizedStringKey, color: Color = Palette.link, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading).foregroundStyle(color).frame(minHeight: Touch.size).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(model.errand.isRunning || model.client.isOffline || model.working != nil)
    }

    /// The subscription has no room left: nothing is broken.
    private var isLimit: Bool { row.message.status == .failed && row.message.failure == .quota }

    private var engine: String {
        let name = row.message.backend ?? ""
        return model.client.backends.first { $0.name == name }?.label ?? Backend.name(name)
    }

    private var symbol: String {
        switch row.message.status {
        case _ where isLimit: "hourglass"
        case .stopped: "stop.circle"
        case .interrupted: "bolt.slash"
        default: "exclamationmark.triangle"
        }
    }

    private var title: LocalizedStringKey {
        switch row.message.status {
        case .stopped: "Arrêté"
        case .interrupted: "Coupé par un redémarrage du serveur"
        default:
            switch row.message.failure {
            case .quota: "Limite de \(engine) atteinte"
            case .login: model.client.backends.first { $0.name == row.message.backend }?.providers == true ? "Ce fournisseur refuse la connexion" : "Ce moteur est déconnecté"
            case .timeout: "L’agent a mis trop de temps"
            default: "L’agent n’a pas pu répondre"
            }
        }
    }
}

/// Under a finished answer. On the iPhone, the rest of its menu is there too.
struct AnswerActions: View {
    let row: MessageRow
    let model: ChatModel
    @State private var isCopied = false

    var body: some View {
        HStack(spacing: 0) {
            if !row.message.text.isEmpty {
                Button {
                    Clipboard.copy(row.message.text)
                    isCopied = true
                } label: {
                    icon(isCopied ? "checkmark" : "square.on.square").contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(isCopied ? "Copié" : "Copier")
                if row.message.status == .done { listen }
                ShareLink(item: row.message.text) { icon("square.and.arrow.up") }.accessibilityLabel("Partager")
            }
            #if os(iOS)
            if !row.message.text.isEmpty || model.canBranch(from: row) { MoreButton(row: row, model: model) }  // or its menu is empty
            #endif
            // At the end: the others stay under the finger.
            if let playback {
                Button { model.changeSpeed() } label: {
                    Text(verbatim: playback.speedLabel)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(minWidth: Touch.size, minHeight: Touch.size)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Vitesse de lecture")
                .accessibilityValue(playback.speedLabel)
                .accessibilityIdentifier("answer-speed")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.muted)
        .padding(.leading, (20 - Touch.size) / 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }

    private var playback: VoiceNoteView.Playback? { model.playback(of: row.id) }

    private var listen: some View {
        Button { model.listen(to: row) } label: {
            if playback?.isLoading == true {
                ProgressView().controlSize(.small).frame(width: Touch.size, height: Touch.size)
            } else {
                icon(playback == nil ? "speaker.wave.2" : playback?.isPlaying == true ? "pause.fill" : "play.fill")
            }
        }
        .accessibilityLabel(playback?.isLoading == true ? "Annuler la lecture" : playback?.isPlaying == true ? "Mettre en pause" : "Écouter")
        .accessibilityIdentifier("listen")
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: Touch.symbol)).frame(width: Touch.size, height: Touch.size).contentShape(.rect)
    }
}
