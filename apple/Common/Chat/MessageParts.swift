import SubaCore
import SubaUI
import SwiftUI

/// What the user wrote.
struct MessageBubble: View {
    let row: MessageRow

    var body: some View {
        BubbleView(row.message.words).modifier(DeliveryMark(row: row, sent: "Ton message"))
    }
}

/// What the user said.
struct VoiceNoteRow: View {
    let file: File
    @Bindable var row: MessageRow
    let model: ChatModel

    var body: some View {
        VoiceNoteView(file.info, playback: model.playback(of: file.id), isUnfolded: $row.isUnfolded) { action in
            switch action {
            case .toggle: model.listen(to: file)
            case .seek(let progress): Voice.shared.player.seek(to: progress)
            case .changeSpeed: model.changeSpeed()
            }
        }
        .modifier(DeliveryMark(row: row))
        .padding(.top, row.beginning == .file(file.id) ? 0 : 8)
    }
}

/// A clock beside what has not left yet, without moving anything.
private struct DeliveryMark: ViewModifier {
    let row: MessageRow
    /// What VoiceOver says of it once it has left.
    var sent: LocalizedStringKey = ""
    @State private var isLate = false

    func body(content: Content) -> some View {
        content
            .accessibilityValue(isLate ? state?.words ?? "Pas encore envoyé" : sent)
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
        Text(text.inUserWords)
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

/// Such as « Nouveau départ · hier 08:00 », in the middle of a thin wave.
struct FreshStart: View {
    let date: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            wave.scaleEffect(x: -1)  // both start from the words
            Text("Nouveau départ\(typeSize.isAccessibilitySize ? "\n" : " · ")\(moment)")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .layoutPriority(1)
            wave
        }
        .foregroundStyle(Palette.muted)
        .padding(.top, 24)
        .padding(.bottom, 8)
        .padding(.horizontal, -MessageRowView.margin)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nouveau départ, \(Self.spoken.string(from: date))")
        .accessibilityIdentifier("wave")
    }

    private var wave: some View {
        Wave().stroke(lineWidth: 1).opacity(0.6).frame(minWidth: 20, maxHeight: 4)
    }

    private var moment: String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return date.short == time ? time : "\(date.short) \(time)"
    }

    /// « hier à 08:00 », « 12 décembre 2026 à 08:00 ».
    private static let spoken = {
        let formatter = DateFormatter()
        (formatter.dateStyle, formatter.timeStyle) = (.long, .short)
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}

private struct Wave: Shape {
    /// From one crossing of the middle to the next.
    private static let half: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            var x = rect.minX, height = rect.height
            while x < rect.maxX {
                // A curve only goes half as far as its control point.
                path.addQuadCurve(to: CGPoint(x: x + Self.half, y: rect.midY), control: CGPoint(x: x + Self.half / 2, y: rect.midY - height))
                (x, height) = (x + Self.half, -height)
            }
        }
    }
}

/// Under a message that waits for the end of the answer.
struct JoinButton: View {
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        Button { model.join(row) } label: {
            Text("Envoyer maintenant").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.link).frame(minHeight: Touch.size).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(model.errand.isRunning || model.client.isOffline)
        .accessibilityIdentifier("join")
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Under a message that the server does not want.
struct RefusalView: View {
    let row: MessageRow
    let model: ChatModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let line = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8)) : AnyLayout(HStackLayout(spacing: 20))
        VStack(alignment: .trailing, spacing: 0) {
            Text(reason).font(.footnote).foregroundStyle(Palette.danger).multilineTextAlignment(.trailing)
            line {
                Button("Supprimer", role: .destructive) { model.client.discard(row.id) }.tint(Palette.danger)
                Button("Réessayer") { model.client.retry(row.id) }.tint(Palette.link)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderless)
            .frame(minHeight: Touch.size)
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

/// A file of a message, but for its pictures.
struct FileRow: View {
    let file: File
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        let isMine = row.message.role == .user
        MessageFileView(file, in: model.files, isMine: isMine, stop: isMine ? { model.takeBack(file) } : nil) { model.open(file) }
            .padding(.top, 8)
    }
}

/// The pictures of a message, or of several.
struct PicturesRow: View {
    let row: MessageRow
    let model: ChatModel
    @Environment(\.contentWidth) private var width

    var body: some View {
        let isMine = row.message.role == .user
        AlbumView(row.album, picture: model.picture)
            .overlay { if isMine { leaving } }
            .frame(width: isMine || row.album.count == 1 ? min(width * 0.81, 300) : width)
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
            .padding(.top, 8)
    }

    /// The first one that has not left. A picture that comes shows it in its own place.
    @ViewBuilder private var leaving: some View {
        if let file = row.album.first(where: { !$0.complete && model.files.transfer($0.id).state != .idle }) {
            let state = model.files.transfer(file.id).state
            if case .failed = state {
                Button { model.stuck = file } label: { TransferRing(state) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ce fichier n’est pas parti")
            } else {
                TransferRing(state) { model.takeBack(file) }.accessibilityIdentifier("leaving")
            }
        }
    }
}

/// The only place where a block is drawn.
struct BlockRow: View {
    let block: Block
    let row: MessageRow
    let model: ChatModel

    var body: some View {
        let pending = row.pendingAnswers[block.id]
        // Also with an answer that was refused: the user has to know what « Réessayer » would send.
        MessageBlockView(
            pending?.answer.map(block.answered) ?? block, files: row.message.files,
            delivery: pending.map { $0.error == nil ? .waiting : .refused } ?? .settled,
            isConnected: model.client.isConnected, actions: model.actions(of: row.id)
        )
        .padding(.top, 12)
        .padding(.bottom, row.past.contains(.block(block.id)) ? 12 : 0)  // the answer follows it
    }
}
