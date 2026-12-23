import SubaCore
import SubaUI
import SwiftUI

/// How a turn ended, when it is not by an answer. A3 adds its buttons: « Reprendre », « Relancer », « Continuer avec… ».
struct OutcomeView: View {
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(row.message.status == .failed ? Palette.danger : Palette.muted)
            if let date = row.message.retryAt {
                Text("Reprend à \(date, format: .dateTime.hour().minute())").font(.subheadline).foregroundStyle(Palette.muted)
            }
            if row.message.status == .failed, let error = row.message.error, !error.isEmpty {
                DisclosureGroup("Message du moteur") {
                    Text(error).font(.footnote.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .font(.footnote)
                .tint(Palette.muted)
                .foregroundStyle(Palette.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .padding(.top, 12)
        .accessibilityIdentifier("outcome")
    }

    private var symbol: String {
        switch row.message.status {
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
            case .quota: "Le quota de ce moteur est épuisé"
            case .login: "Ce moteur est déconnecté"
            case .timeout: "L’agent a mis trop de temps"
            default: "L’agent n’a pas pu répondre"
            }
        }
    }
}

/// Under a finished answer. A3 adds « Continuer dans une nouvelle discussion », and A7 « Écouter ».
struct AnswerActions: View {
    let row: MessageRow
    let model: ChatModel
    @State private var isCopied = false

    var body: some View {
        HStack(spacing: 0) {
            Button {
                UIPasteboard.general.string = row.message.text
                isCopied = true
            } label: {
                icon(isCopied ? "checkmark" : "square.on.square").contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(isCopied ? "Copié" : "Copier")
            ShareLink(item: row.message.text) { icon("square.and.arrow.up") }.accessibilityLabel("Partager")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.muted)
        .padding(.leading, -12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 17)).frame(width: 44, height: 44).contentShape(.rect)
    }
}
