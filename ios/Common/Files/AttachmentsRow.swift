import ImageIO
import SubaCore
import SubaUI
import SwiftUI

/// What waits to leave, above the field. Nothing at all when nothing waits.
struct AttachmentsRow: View {
    let attachments: Attachments
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 68

    var body: some View {
        if !attachments.isEmpty || attachments.isLocating {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if attachments.isLocating || attachments.place != nil { place }
                    ForEach(attachments.items) { item in
                        Chip(item: item, height: min(height, 110)) { attachments.remove(item) }
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .defaultScrollAnchor(.trailing, for: .sizeChanges)
            .accessibilityIdentifier("attachments")
        }
    }

    private var place: some View {
        HStack(spacing: 10) {
            Image(systemName: "location.fill").foregroundStyle(Palette.link)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ma position").font(.footnote.weight(.semibold)).foregroundStyle(Palette.text)
                Text(attachments.place.map(Self.short) ?? String(localized: "Recherche…")).font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 240)
        .frame(height: min(height, 110))
        .background(Palette.card, in: .rect(cornerRadius: 16))
        .removable(Text("Ma position")) { attachments.removePlace() }
    }

    /// Its first line, without what the user knows.
    private static func short(_ place: String) -> String {
        String(place.split(separator: "\n").first?.drop { $0 != ":" }.dropFirst(2) ?? "")
    }
}

private struct Chip: View {
    let item: Attachments.Item
    let height: CGFloat
    let remove: () -> Void

    private var isPicture: Bool { item.preview != nil }

    var body: some View {
        Group {
            if isPicture {
                Palette.field.overlay { Preview(url: item.preview) }.frame(width: height, height: height)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(isFailed ? Palette.danger : Palette.muted)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name).font(.footnote.weight(.semibold)).foregroundStyle(Palette.text).truncationMode(.middle)
                        Text(verbatim: details).font(.caption).monospacedDigit().foregroundStyle(isFailed ? Palette.danger : Palette.muted)
                    }
                    .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: 230)
                .frame(height: height)
                .background(Palette.card)
            }
        }
        .clipShape(.rect(cornerRadius: 16))
        .removable(Text(verbatim: item.name), action: remove)
        .accessibilityValue(Text(verbatim: details))
        .accessibilityIdentifier("attachment")
    }

    private var isFailed: Bool {
        if case .failed = item.state { true } else { false }
    }

    private var symbol: String {
        switch item.state {
        case .preparing: "hourglass"
        case .ready(.ready(let attachment)): attachment.file.kind.symbol
        case .ready(.known(let file)): file.kind.symbol
        case .failed: "exclamationmark.triangle"
        }
    }

    private var details: String {
        switch item.state {
        case .preparing(let fraction):
            String(localized: "Préparation, \(fraction.formatted(.percent.precision(.fractionLength(0))))")
        case .ready(.ready(let attachment)): Int64(attachment.file.size).formatted(.byteCount(style: .file))
        case .ready(.known(let file)): file.kind.name
        case .failed(let problem): problem.words
        }
    }
}

/// Drawn once, at the size of a chip.
private struct Preview: View {
    let url: URL?
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
        }
        .task(id: url) {
            guard let url else { return }
            image = await Self.draw(url)
        }
    }

    @concurrent private nonisolated static func draw(_ url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 660,
        ] as CFDictionary)
    }
}

extension View {
    /// The cross in the corner. It is easier to touch than it looks.
    fileprivate func removable(_ name: Text, action: @escaping () -> Void) -> some View {
        overlay(alignment: .topTrailing) {
            Button(action: action) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color(white: 0.25), in: .circle)
                    .overlay { Circle().stroke(Palette.background, lineWidth: 2) }
                    .frame(width: 40, height: 40)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Retirer \(name)"))
            .offset(x: 14, y: -14)
        }
        .accessibilityElement(children: .contain)
    }
}
