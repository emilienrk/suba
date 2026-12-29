import AppKit
import SwiftUI

/// The rows of a conversation, the newest first, at the bottom. The view that holds them is not flipped: its origin is at the
/// bottom, so older messages are added at its far end, which never moves what is on screen.
///
/// The same idea as the list of the iPhone, whose code it does not share: that one is set for a finger at 120 Hz.
final class RowList: NSScrollView {
    /// Gives a cell the content of a row, as wide as `column`.
    var fill: (RowID, RowCell) -> Void = { _, _ in }
    /// Cells of the same kind take each other's place.
    var kind: (RowID) -> String = { _ in "" }
    /// Null when only its cell can tell. A row without height has no cell.
    var firstHeight: (RowID) -> CGFloat? = { _ in nil }
    /// The user moved it: by the trackpad, a wheel, the scroller or a key.
    var onUserScroll: () -> Void = {}
    /// It moved, whoever did it.
    var onScroll: () -> Void = {}
    /// The mouse is over this row.
    var onHover: (RowID) -> Void = { _ in }

    private(set) var ids: [RowID] = []
    /// A cell was built since the last frame.
    private(set) var hasBuilt = false

    private let rows = Rows()
    private var indexes: [RowID: Int] = [:]
    /// Every height known so far. A row keeps its own when it comes back.
    private var heights: [RowID: CGFloat] = [:]
    private var tops: [CGFloat] = [0]
    private var cells: [RowID: RowCell] = [:]
    private var pool: [String: [RowCell]] = [:]
    private var width: CGFloat = 0
    private var knownHeight: CGFloat = 0
    private var isMovedByUs = false
    private(set) var goesDown = false
    private var last: CGFloat = 0

    private static let guess: CGFloat = 60
    /// Longer lines are tiring to read.
    static let widest: CGFloat = 760
    /// SwiftUI keeps an observation of every message that a cell has shown, until that message changes: never, for an old one.
    /// They go away with the cell.
    private static let mostFills = 60

    override init(frame: NSRect) {
        super.init(frame: frame)
        documentView = rows
        rows.list = self
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false  // ours keep what is being read in its place
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Where it is

    /// The height of the content under the bottom of the list. Negative when the bars cover its beginning.
    var offset: CGFloat {
        get { contentView.bounds.minY }
        set {
            guard newValue != offset else { return }
            isMovedByUs = true
            contentView.setBoundsOrigin(CGPoint(x: 0, y: newValue))
            reflectScrolledClipView(contentView)
            isMovedByUs = false
        }
    }

    /// Where it is when the newest message is on screen.
    var bottom: CGFloat { -contentInsets.bottom }
    var height: CGFloat { contentView.bounds.height }
    var column: CGFloat { min(width, Self.widest) }

    @objc private func moved() {
        if offset != last { goesDown = offset < last }
        last = offset
        needsLayout = true
        if !isMovedByUs { onUserScroll() }
        onScroll()
    }

    // MARK: The mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(at: event.locationInWindow)
    }

    func hover() { if let window, window.isKeyWindow { hover(at: window.mouseLocationOutsideOfEventStream) } }

    func hover(at point: NSPoint) {
        let height = rows.convert(point, from: nil).y
        if let index = range(from: height, to: height + 1).first { onHover(ids[index]) }
    }

    // MARK: Rows

    /// `forgetting` are rows whose height is not right any more.
    func set(_ new: [RowID], forgetting: Set<RowID> = []) {
        if new != ids {
            ids = new
            indexes = Dictionary(uniqueKeysWithValues: new.enumerated().map { ($1, $0) })
            for (id, cell) in cells where indexes[id] == nil { recycle(id, cell) }
            for id in heights.keys where indexes[id] == nil { heights[id] = nil }
        }
        for id in forgetting where cells[id] == nil { heights[id] = nil }
        place(from: 0)
    }

    func index(of id: RowID) -> Int? { indexes[id] }

    /// From the bottom: its beginning is its `maxY`.
    func rect(at index: Int) -> CGRect {
        CGRect(x: 0, y: tops[index], width: width, height: tops[index + 1] - tops[index])
    }

    func cell(of id: RowID) -> RowCell? { cells[id] }

    func height(of id: RowID) -> CGFloat? { heights[id] }

    func setHeight(_ height: CGFloat, of id: RowID) {
        guard let index = indexes[id], heights[id] != height else { return }
        heights[id] = height
        place(from: index)
    }

    /// The height that the content of a row asks for. Builds its cell if it has none.
    func measure(_ id: RowID) -> CGFloat {
        (cells[id] ?? build(id)).asked
    }

    /// The same, when the content has just changed: its cell would only know it one frame later.
    func measureNow(_ id: RowID) -> CGFloat {
        if let cell = cells[id] {
            cell.selects = false
            fill(id, cell)
        }
        return measure(id)
    }

    /// The column has another width. The first row that begins on the screen stays where it is.
    private func measureAgain() {
        let ceiling = offset + height - contentInsets.top
        let reading = (visible.last { tops[$0 + 1] <= ceiling } ?? visible.last).map { ids[$0] }
        func beginning() -> CGFloat? { reading.flatMap { indexes[$0] }.map { tops[$0 + 1] - offset } }
        let isAtBottom = offset <= bottom + 1, before = beginning()
        for (id, cell) in cells where !cell.hasKeyboard { recycle(id, cell) }
        heights.removeAll()
        place(from: 0)
        func settle() {
            if isAtBottom { offset = bottom } else if let before, let now = beginning() { offset += now - before }
        }
        for _ in 0..<5 {
            settle()
            guard takeHeights(in: visible) else { break }
        }
        settle()
    }

    private func place(from start: Int) {
        tops.removeLast(tops.count - min(start, tops.count - 1) - 1)
        tops.reserveCapacity(ids.count + 1)
        for index in (tops.count - 1)..<ids.count {
            let id = ids[index]
            if heights[id] == nil, let height = firstHeight(id) { heights[id] = height }
            tops.append(tops[index] + (heights[id] ?? Self.guess))
        }
        // AppKit keeps the list inside of its content, and would move it for the instant when that is shorter.
        let before = offset
        isMovedByUs = true
        rows.setFrameSize(CGSize(width: width, height: tops[ids.count]))
        isMovedByUs = false
        offset = before
        needsLayout = true
    }

    // MARK: Cells

    private func build(_ id: RowID) -> RowCell {
        hasBuilt = true
        let kind = kind(id), cell = pool[kind]?.popLast() ?? RowCell(kind: kind)
        (cell.selects, cell.makeMenu) = (false, nil)
        fill(id, cell)
        cell.isHidden = false
        if cell.superview == nil { rows.addSubview(cell) }
        cells[id] = cell
        return cell
    }

    private func recycle(_ id: RowID, _ cell: RowCell) {
        cells[id] = nil
        guard cell.fills < Self.mostFills else { return cell.removeFromSuperview() }
        cell.isHidden = true
        pool[cell.kind, default: []].append(cell)
    }

    /// The rows between two heights of the content.
    private func range(from low: CGFloat, to high: CGFloat) -> Range<Int> {
        func first(_ isPast: (Int) -> Bool) -> Int {
            var low = 0, high = ids.count
            while low < high {
                let middle = (low + high) / 2
                if isPast(middle) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let start = first { tops[$0 + 1] > low }
        return start..<max(start, first { tops[$0] >= high })
    }

    var visible: Range<Int> { range(from: offset, to: offset + height) }

    override func layout() {
        super.layout()
        layOutRows()
    }

    func layOutRows() {
        if knownHeight != height {
            // The lines at the top stay where they are, not those at the bottom as AppKit would have it.
            if knownHeight > 0 { offset = offset <= bottom + 1 ? bottom : max(offset + knownHeight - height, bottom) }
            knownHeight = height
        }
        let new = contentView.bounds.width
        if width != new {
            let isFirst = width == 0, before = column  // nothing is being read yet: the list opens at its bottom
            width = new
            if isFirst || column == before { place(from: 0) } else { measureAgain() }
        }
        guard width > 0, !ids.isEmpty else { return }
        // A height that was only guessed changes which rows are on screen.
        for _ in 0..<5 where !takeHeights(in: visible) { break }
        for index in visible where tops[index + 1] > tops[index] && cells[ids[index]] == nil { _ = build(ids[index]) }
        let kept = (offset - 3 * height)...(offset + 4 * height)
        for (id, cell) in cells {
            guard let index = indexes[id] else { continue }
            let rect = rect(at: index)
            if !kept.overlaps(rect.minY...rect.maxY), !cell.hasKeyboard { recycle(id, cell) } else { cell.place(in: rect, column) }
        }
    }

    /// Takes the heights that are missing among these rows, without moving the others. False when none was.
    private func takeHeights(in range: Range<Int>) -> Bool {
        let missing = range.filter { heights[ids[$0]] == nil }
        guard let first = missing.first else { return false }
        let anchor = visible.last { heights[ids[$0]] != nil }, before = anchor.map { tops[$0] }
        for index in missing { heights[ids[index]] = measure(ids[index]) }
        place(from: first)
        if let anchor, let before, tops[anchor] != before { offset += tops[anchor] - before }
        return true
    }

    /// Builds one of the rows that will come on screen, the closest first. False when they are all there.
    func prepareNext() -> Bool {
        defer { hasBuilt = false }
        guard !hasBuilt, width > 0, !ids.isEmpty else { return hasBuilt }
        let ahead = 1.5 * height, visible = visible
        let older = range(from: offset + height, to: offset + height + ahead), newer = range(from: offset - ahead, to: offset)
        func isMissing(_ index: Int) -> Bool { cells[ids[index]] == nil && (heights[ids[index]] ?? 1) > 0 }
        let candidates = [older.first { $0 >= visible.upperBound && isMissing($0) }, newer.last { $0 < visible.lowerBound && isMissing($0) }]
        guard let index = (goesDown ? candidates.reversed() : candidates).compactMap(\.self).first else { return false }
        if !takeHeights(in: index..<(index + 1)) { _ = build(ids[index]) }
        needsLayout = true
        return true
    }

    // MARK: Changes

    /// Changes rows without moving the highest one on screen. `growing` are those that grow by their end: the edge to keep is
    /// their beginning.
    func keepingPlace(growing: Set<RowID> = [], _ change: () -> Void) {
        func place(_ id: RowID) -> CGFloat? {
            guard let index = indexes[id] else { return nil }
            return (growing.contains(id) ? tops[index + 1] : tops[index]) - offset
        }
        // The highest one that is still there afterwards.
        let before = visible.reversed().compactMap { index in place(ids[index]).map { (ids[index], $0) } }
        change()
        guard let (id, old) = before.first(where: { indexes[$0.0] != nil }), let new = place(id), new != old else { return }
        offset += new - old
    }

    // MARK: Accessibility

    fileprivate var visibleCells: [RowCell] { visible.reversed().compactMap { cells[ids[$0]] } }

    private final class Rows: NSView {
        weak var list: RowList?

        /// AppKit draws ahead of a scroll. `prepareNext` does, one row at a time.
        override func prepareContent(in rect: NSRect) { super.prepareContent(in: visibleRect) }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .list }
        override func accessibilityLabel() -> String? { String(localized: "Messages") }
        override func accessibilityIdentifier() -> String { "messages" }
        /// From top to bottom.
        override func accessibilityChildren() -> [Any]? { list?.visibleCells }
    }
}

/// A row, whose content is a column in its middle.
final class RowCell: NSView {
    let kind: String
    /// Its text can be selected.
    var selects = false
    private(set) var fills = 0
    private var content: NSHostingView<AnyView>?

    init(kind: String) {
        self.kind = kind
        super.init(frame: .zero)
        clipsToBounds = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Null: the content has its own.
    var makeMenu: (() -> NSMenu?)?

    /// A right click is for the message, even on its text, whose own menu would only copy.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let found = super.hitTest(point)
        guard found != nil, makeMenu != nil, let event = NSApp.currentEvent else { return found }
        return event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control) ? self : found
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() ?? super.menu(for: event) }

    override var isFlipped: Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    /// The view has the width of the column, and says itself how tall it is.
    func fill(_ view: some View) {
        fills += 1
        if let content {
            content.rootView = AnyView(view)
        } else {
            let new = NSHostingView(rootView: AnyView(view))
            new.sizingOptions = .intrinsicContentSize
            new.safeAreaRegions = []
            addSubview(new)
            content = new
        }
    }

    var asked: CGFloat { content?.intrinsicContentSize.height ?? 0 }

    /// The user is typing in it: it must not become the row of another message, however far they scroll.
    var hasKeyboard: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

    func place(in rect: CGRect, _ column: CGFloat) {
        if frame != rect { frame = rect }
        let inside = CGRect(x: ((rect.width - column) / 2).rounded(), y: 0, width: column, height: rect.height)
        if let content, content.frame != inside { content.frame = inside }
    }
}
