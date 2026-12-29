import SubaCore
import SwiftUI

/// A file of a message: a video or a picture at its size, and a card for the rest. Its height only depends on the file, on the
/// width and on the size of the text: what comes later, or fails, changes nothing to it.
///
/// The pictures of a message go to `AlbumView`, with `Files.picture` and `transfer(_:stop:)` over it.
public struct MessageFileView: View {
    @Environment(\.contentWidth) private var width
    private let file: File
    private let files: Files
    private let isMine: Bool
    private let open: () -> Void
    private let stop: (() -> Void)?
    private let transfer: Transfer

    /// `stop` takes back a message that has not left whole. A download stops by itself.
    public init(_ file: File, in files: Files, isMine: Bool, stop: (() -> Void)? = nil, open: @escaping () -> Void) {
        (self.file, self.files, self.isMine, self.stop, self.open) = (file, files, isMine, stop, open)
        transfer = files.transfer(file.id)
    }

    public var body: some View {
        Group {
            if !file.isDeleted, file.kind == .video || file.kind == .image { picture } else { card }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(file.kind.name), \(file.title)"))
        .accessibilityValue(Text(verbatim: line))
        .accessibilityAddTraits(file.isDeleted ? [] : .isButton)
        .accessibilityActions { if let cancel { Button(action: cancel) { Text("Annuler", bundle: .module) } } }
        .accessibilityIdentifier("file")
    }

    /// Under the name: what it is, or what happens to it.
    private var line: String {
        if file.isDeleted { return String(localized: "Supprimé", bundle: .module) }
        return switch transfer.state {
        case .idle: file.details
        case .waiting: String(localized: "En attente", bundle: .module)
        case .moving(let fraction):
            String(localized: "\(fraction.formatted(.percent.precision(.fractionLength(0)))) de \(Int64(file.size).formatted(.byteCount(style: .file)))", bundle: .module)
        case .failed(let problem): problem.words
        }
    }

    private var isMoving: Bool {
        switch transfer.state {
        case .waiting, .moving: true
        case .idle, .failed: false
        }
    }

    /// A file that is complete can only be on its way here.
    private var cancel: (() -> Void)? {
        guard isMoving else { return nil }
        return file.complete ? { [files, file] in Task { await files.cancel(file.id) } } : stop
    }

    // MARK: Pictures

    private var pictureSize: CGSize {
        let most = min(width * 0.81, 300), height = min(most / file.ratio, 340)
        return CGSize(width: height * file.ratio, height: height)
    }

    private var picture: some View {
        Button(action: open) {
            FilePreview(file, in: files)
                .overlay {
                    if file.kind == .video, transfer.state == .idle {
                        Image(systemName: "play.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(.black.opacity(0.55), in: .circle)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if file.kind == .video, let seconds = file.info.seconds {
                        Text(Duration.seconds(seconds), format: .time(pattern: .minuteSecond))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: .capsule)
                            .padding(8)
                    }
                }
        }
        .buttonStyle(.plain)
        .overlay { if transfer.state != .idle { TransferRing(transfer.state, stop: cancel).allowsHitTesting(isMoving) } }
        .overlay(alignment: .bottom) {
            if case .failed(let problem) = transfer.state {
                Text(verbatim: problem.words)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.7), in: .capsule)
                    .padding(8)
            }
        }
        .frame(width: pictureSize.width, height: pictureSize.height)
        .clipShape(.rect(cornerRadius: 20))
    }

    // MARK: Cards

    private var card: some View {
        HStack(spacing: 12) {
            ZStack {
                if file.isDeleted {
                    Image(systemName: "trash").font(.system(size: 21, weight: .light)).foregroundStyle(Palette.muted)
                } else if transfer.state == .idle {
                    FilePreview(file, in: files, symbolSize: 21).clipShape(.rect(cornerRadius: 10))
                } else {
                    TransferRing(transfer.state, stop: cancel)
                }
            }
            .frame(width: Touch.size, height: Touch.size)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(file.isDeleted ? Palette.muted : Palette.text)
                Text(verbatim: line).font(.footnote).monospacedDigit().foregroundStyle(isFailed ? Palette.danger : Palette.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: min(width * 0.81, 320))
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .contentShape(.rect(cornerRadius: 20))
        .onTapGesture { if !file.isDeleted { open() } }
    }

    private var isFailed: Bool {
        if !file.isDeleted, case .failed = transfer.state { true } else { false }
    }
}
