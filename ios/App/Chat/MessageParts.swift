import SubaCore
import SubaUI
import SwiftUI

/// What the user wrote. A clock shows beside it while it has not left, without moving anything.
struct MessageBubble: View {
    let row: MessageRow
    @State private var isLate = false

    var body: some View {
        BubbleView(row.message.text)
            .accessibilityValue(isLate ? state?.words ?? "Pas encore envoyé" : "")
            .overlay(alignment: .bottomLeading) {
                if let state, isLate {
                    HStack(spacing: 4) {
                        Image(systemName: state.symbol)
                        if let words = state.words { Text(words) }
                    }
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("delivery")
                    .transition(.opacity)
                }
            }
            // On a good network, it would only flash.
            .task(id: state?.symbol) {
                isLate = false
                guard state != nil, (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
                withAnimation(.easeOut(duration: 0.2)) { isLate = true }
            }
    }

    private var state: (symbol: String, words: LocalizedStringKey?)? {
        if row.delivery == .leaving { return ("clock", nil) }
        return row.message.status == .queued ? ("hourglass", "En attente") : nil
    }
}

/// What came from another app with the message: not the user's words.
struct SharedTextView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Palette.muted)
            .lineLimit(6)
            .padding(12)
            .background(Palette.card, in: .rect(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.bottom, 4)
    }
}

/// Such as « Secret enregistré ».
struct EventLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

/// Under a message that the server does not want.
struct RefusalView: View {
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(reason).font(.footnote).foregroundStyle(Palette.danger).multilineTextAlignment(.trailing)
            HStack(spacing: 20) {
                Button("Supprimer", role: .destructive) { model.client.discard(row.id) }.tint(Palette.danger)
                Button("Réessayer") { model.client.retry(row.id) }.tint(Palette.link)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderless)
            .frame(minHeight: 44)
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var reason: LocalizedStringKey {
        guard case .refused(let code) = row.delivery else { return "" }
        return switch APIError.Code(rawValue: code) {
        case .noSpace: "Pas envoyé : le serveur n’a plus de place."
        case .tooLarge: "Pas envoyé : ce message est trop long."
        case .notFound: "Pas envoyé : cet agent n’existe plus."
        default: "Pas envoyé : le serveur a refusé ce message."
        }
    }
}

/// A file of a message: its name for now. Pictures, sounds and pages come in A5.
struct FileRow: View {
    let file: File
    let row: MessageRow

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc").foregroundStyle(Palette.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(Int64(file.size), format: .byteCount(style: .file)).font(.footnote).foregroundStyle(Palette.muted)
            }
        }
        .padding(12)
        .background(Palette.card, in: .rect(cornerRadius: 14))
        .frame(maxWidth: .infinity, alignment: row.message.role == .user ? .trailing : .leading)
        .padding(.top, 8)
    }
}

/// The only place where a block is drawn. Until its card is there, it shows what the server says of it in words.
struct BlockRow: View {
    let block: Block
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        Text(shown.text)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Palette.card, in: .rect(cornerRadius: 20))
            .padding(.top, 12)
            .accessibilityIdentifier("block")
    }

    /// With the answer that is on its way. One that was refused is not an answer: its card has to say so.
    private var shown: Block {
        guard let pending = row.pendingAnswers[block.id], pending.error == nil, let answer = pending.answer else { return block }
        return block.answered(answer)
    }
}
