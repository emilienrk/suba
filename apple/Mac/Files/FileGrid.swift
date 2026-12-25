import SubaCore
import SubaUI
import SwiftUI

/// As in the Finder: a click selects, a double click opens, the space bar shows.
struct FileGrid<Menu: View>: View {
    let entries: [FileEntry]
    @Binding var selection: Set<String>
    let about: (File) -> String
    let open: (FileEntry) -> Void
    @ViewBuilder let menu: (Set<String>) -> Menu
    /// The last ones are on the screen.
    let more: () -> Void
    @Environment(Client.self) private var client
    /// Where a selection with Shift or with the arrows starts from.
    @State private var anchor: String?
    @State private var width: CGFloat = 0
    @FocusState private var isFocused: Bool

    private static var least: CGFloat { 140 }
    private static var gap: CGFloat { 16 }
    private var columns: Int { max(Int((width + Self.gap) / (Self.least + Self.gap)), 1) }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap, alignment: .top), count: columns), spacing: Self.gap) {
                    ForEach(entries) { entry in
                        tile(entry)
                            .contextMenu { menu(selection.contains(entry.id) ? selection : [entry.id]) }
                            .onAppear { if entry.id == entries.last?.id { more() } }
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 0, alignment: .top)
                .background { Color.clear.contentShape(.rect).onTapGesture { selection = [] } }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onKeyPress(.space) { openSelected() }
            .onKeyPress(.return) { openSelected() }
            .onKeyPress(.escape) {
                guard !selection.isEmpty else { return .ignored }
                selection = []
                return .handled
            }
            .onMoveCommand { move($0, scroll) }
            .onCommand(#selector(NSResponder.selectAll(_:))) { selection = Set(entries.map(\.id)) }
        }
    }

    @ViewBuilder private func tile(_ entry: FileEntry) -> some View {
        let isSelected = selection.contains(entry.id)
        VStack(spacing: 8) {
            switch entry {
            case .folder:
                Image(systemName: "folder").font(.system(size: 40, weight: .light)).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity).frame(height: 108).background(Palette.card)
                    .clipShape(.rect(cornerRadius: 10))
            case .file(let file):
                FilePreview(file, in: client.files)
                    .frame(height: 108)
                    .transfer(client.files.transfer(file.id))
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line) }  // a white document on white
            }
            VStack(spacing: 1) {
                Text(verbatim: entry.name).lineLimit(1).truncationMode(.middle)
                Text(verbatim: detail(entry)).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(1)
            }
        }
        .foregroundStyle(Palette.text)
        .padding(8)
        .background(isSelected ? AnyShapeStyle(.selection.opacity(isFocused ? 0.3 : 0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 16))
        .contentShape(.rect)
        .onTapGesture(count: 2) { open(entry) }
        .simultaneousGesture(TapGesture().onEnded { choose(entry) })
        .modifier(Draggable(file: entry.file))
        .help(Text(verbatim: entry.name))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(entry.name), \(detail(entry))"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { open(entry) }
    }

    private func detail(_ entry: FileEntry) -> String {
        switch entry {
        case .folder(let folder): String(AttributedString(localized: "^[\(folder.files) fichier](inflect: true)").characters)
        case .file(let file): about(file)
        }
    }

    // MARK: The selection

    private func choose(_ entry: FileEntry) {
        isFocused = true
        let keys = NSEvent.modifierFlags
        if keys.contains(.command) {
            selection.formSymmetricDifference([entry.id])
        } else if keys.contains(.shift), let from = entries.firstIndex(where: { $0.id == anchor }), let to = entries.firstIndex(where: { $0.id == entry.id }) {
            selection = Set(entries[min(from, to)...max(from, to)].map(\.id))
            return
        } else {
            selection = [entry.id]
        }
        anchor = entry.id
    }

    private func move(_ direction: MoveCommandDirection, _ scroll: ScrollViewProxy) {
        guard let last = entries.indices.last else { return }
        let step = switch direction {
        case .left: -1
        case .right: 1
        case .up: -columns
        case .down: columns
        @unknown default: 0
        }
        let index = entries.firstIndex { $0.id == anchor && selection.contains($0.id) }.map { min(max($0 + step, 0), last) } ?? 0
        (anchor, selection) = (entries[index].id, [entries[index].id])
        scroll.scrollTo(entries[index].id)
    }

    private func openSelected() -> KeyPress.Result {
        guard selection.count == 1, let entry = entries.first(where: { selection.contains($0.id) }) else { return .ignored }
        open(entry)
        return .handled
    }
}

private struct Draggable: ViewModifier {
    let file: File?
    @Environment(Client.self) private var client

    func body(content: Content) -> some View {
        if let file { content.onDrag { file.provider(in: client.files) } } else { content }
    }
}

/// The same in columns.
struct FileTable<Menu: View>: View {
    let entries: [FileEntry]
    @Binding var selection: Set<String>
    let about: (File) -> String
    let open: (FileEntry) -> Void
    @ViewBuilder let menu: (Set<String>) -> Menu
    let more: () -> Void
    @Environment(Client.self) private var client
    private let choices = FileChoices()

    init(entries: [FileEntry], selection: Binding<Set<String>>, about: @escaping (File) -> String, open: @escaping (FileEntry) -> Void,
         menu: @escaping (Set<String>) -> Menu, more: @escaping () -> Void) {
        (self.entries, _selection, self.about, self.open, self.menu, self.more) = (entries, selection, about, open, menu, more)
    }

    /// The server's orders only go one way.
    private var order: Binding<[KeyPathComparator<FileEntry>]> {
        Binding {
            switch choices.order {
            case .date: [KeyPathComparator(\.date, order: .reverse)]
            case .name: [KeyPathComparator(\.name)]
            case .size: [KeyPathComparator(\.size, order: .reverse)]
            }
        } set: { orders in
            switch orders.first?.keyPath {
            case \FileEntry.name: choices.order = .name
            case \FileEntry.size: choices.order = .size
            default: choices.order = .date
            }
        }
    }

    var body: some View {
        Table(of: FileEntry.self, selection: $selection, sortOrder: order) {
            TableColumn("Nom", value: \.name) { entry in
                HStack(spacing: 8) {
                    Group {
                        if let file = entry.file {
                            FilePreview(file, in: client.files, symbolSize: 12).clipShape(.rect(cornerRadius: 4))
                        } else {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 24, height: 24)
                    Text(verbatim: entry.name).truncationMode(.middle)
                    if let file = entry.file, case .moving(let done) = client.files.transfer(file.id).state {
                        ProgressView(value: done).progressViewStyle(.circular).controlSize(.mini)
                    }
                }
                .onAppear { if entry.id == entries.last?.id { more() } }
            }
            .width(min: 160, ideal: 320)
            TableColumn("Type") { entry in
                if case .folder(let folder) = entry {
                    Text("^[\(folder.files) fichier](inflect: true)").foregroundStyle(.secondary)
                } else if let file = entry.file {
                    Text(verbatim: about(file)).foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 160)
            TableColumn("Date", value: \.date) { entry in
                if let file = entry.file { Text(verbatim: file.createdAt.short).foregroundStyle(.secondary) }
            }
            .width(min: 60, ideal: 90)
            TableColumn("Taille", value: \.size) { entry in
                if let file = entry.file {
                    Text(Int64(file.size), format: .byteCount(style: .file)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .width(min: 60, ideal: 80)
        } rows: {
            ForEach(entries) { entry in TableRow(entry).itemProvider { entry.file?.provider(in: client.files) } }
        }
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self, menu: menu) { ids in entries.first { ids.contains($0.id) }.map(open) }
        .onKeyPress(.space) {
            guard selection.count == 1, let entry = entries.first(where: { selection.contains($0.id) }) else { return .ignored }
            open(entry)
            return .handled
        }
    }
}
