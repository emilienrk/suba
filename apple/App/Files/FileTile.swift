import SubaCore
import SubaUI
import SwiftUI

/// A file of the grid.
struct FileTile: View {
    let file: File
    let about: String
    /// Null: nothing is being selected.
    let isChosen: Bool?
    let action: () -> Void
    @Environment(Client.self) private var client
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                FilePreview(file, in: client.files)
                    .frame(height: 104)
                    .transfer(client.files.transfer(file.id))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.title).font(.subheadline.weight(.semibold)).truncationMode(.middle)
                    Text(verbatim: about).font(.footnote).foregroundStyle(Palette.muted)
                }
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
            .overlay(alignment: .topTrailing) { if let isChosen { Tick(isOn: isChosen).padding(8) } }
            .tile()
        }
        .buttonStyle(.plain)
        .describes(file, about, isChosen)
    }
}

/// The same in the list, with its date, or its size when they are sorted by size.
struct FileLine: View {
    let file: File
    let about: String
    let detail: String
    let isChosen: Bool?
    let action: () -> Void
    @Environment(Client.self) private var client
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let isChosen { Tick(isOn: isChosen) }
                FilePreview(file, in: client.files, symbolSize: 20)
                    .frame(width: 48, height: 48)
                    .transfer(client.files.transfer(file.id))
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file.title).font(.body.weight(.medium)).truncationMode(.middle).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    Text(verbatim: about).font(.footnote).foregroundStyle(Palette.muted).lineLimit(1)
                    if typeSize.isAccessibilitySize { date }
                }
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize { date }
            }
            .line()
        }
        .buttonStyle(.plain)
        .describes(file, "\(about), \(detail)", isChosen)
    }

    private var date: some View {
        Text(verbatim: detail).font(.footnote).monospacedDigit().foregroundStyle(Palette.muted).lineLimit(1)
    }
}

/// Before the files, in the grid and in the list.
struct FolderLink: View {
    let folder: FilePage.Folder
    let layout: FileChoices.Layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationLink(value: folder) {
            if layout == .grid {
                HStack(spacing: 10) {
                    Image(systemName: "folder").font(.title3)
                    words
                    Spacer(minLength: 0)
                }
                .padding(12)
                .tile()
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.system(size: 20)).frame(width: 48, height: 48)  // like the previews
                    words
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                }
                .line()
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("folder-link")
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: folder.name).font(layout == .grid ? .subheadline.weight(.semibold) : .body.weight(.medium))
            Text("^[\(folder.files) fichier](inflect: true)").font(.footnote).foregroundStyle(Palette.muted)
        }
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
    }
}

/// The circle of what can be selected.
private struct Tick: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(.title2)
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(Palette.muted), Palette.accent)
            .background(Palette.background, in: .circle)
            .contentTransition(.symbolEffect(.replace))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

extension View {
    fileprivate func tile() -> some View {
        foregroundStyle(Palette.text)
            .background(Palette.card)
            .clipShape(.rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.line) }  // a white document on white
            .contentShape(.rect(cornerRadius: 20))
            .menuShape(.rect(cornerRadius: 20))
    }

    fileprivate func line() -> some View {
        foregroundStyle(Palette.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Palette.background)
            .contentShape(.rect)
            .menuShape(.rect)
    }

    fileprivate func describes(_ file: File, _ about: String, _ isChosen: Bool?) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(file.title), \(about)"))
            .accessibilityAddTraits(isChosen == true ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("tile")
    }
}
