import SwiftUI
import UIKit

/// The rows of a conversation, upside down: the first one is the newest, at the bottom of the screen. Reading older messages
/// adds rows after the last one, which never moves what is on screen.
///
/// Not a `UITableView`: on an iPhone, each of its updates takes one to five frames at 120 Hz, even when no row moves, and it
/// builds a cell only when it comes on screen. Here a change is a few positions, and `prepareNext` builds ahead of the scroll.
final class RowList: UIScrollView {
    /// Gives a cell the content of a row.
    var fill: (RowID, RowCell) -> Void = { _, _ in }
    /// Cells of the same kind take each other's place.
    var kind: (RowID) -> String = { _ in "" }
    /// Null when only its cell can tell. A row without height has no cell.
    var firstHeight: (RowID) -> CGFloat? = { _ in nil }

    private(set) var ids: [RowID] = []
    /// For the tests: those that hold a row, and those that wait for one.
    var cellCount: Int { cells.count + pool.values.reduce(0) { $0 + $1.count } }
    /// A cell was built since the last frame.
    private(set) var hasBuilt = false

    private var indexes: [RowID: Int] = [:]
    /// Every height known so far. A row keeps its own when it comes back.
    private var heights: [RowID: CGFloat] = [:]
    private var tops: [CGFloat] = [0]
    private var cells: [RowID: RowCell] = [:]
    private var pool: [String: [RowCell]] = [:]
    private var width: CGFloat = 0

    private static let guess: CGFloat = 60
    /// SwiftUI keeps an observation of every message that a cell has shown, until that message changes: never, for an old one.
    /// They go away with the cell.
    private static let mostFills = 60

    override init(frame: CGRect) {
        super.init(frame: frame)
        transform = CGAffineTransform(scaleX: 1, y: -1)
        scrollsToTop = false  // its top is the bottom of the screen
        alwaysBounceVertical = true
        contentInsetAdjustmentBehavior = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The cells near an edge would add the safe area to their height, and change as they move. The insets are ours.
    override var safeAreaInsets: UIEdgeInsets { .zero }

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
        (cells[id] ?? build(id)).fit(width)
    }

    /// The same, when the content has just changed: its cell would only know it one frame later.
    func measureNow(_ id: RowID) -> CGFloat {
        if let cell = cells[id] { fill(id, cell) }
        return measure(id)
    }

    /// Nothing is right any more: the size of the text changed. The first row that begins on the screen stays where it is.
    func measureAgain() {
        let ceiling = bounds.maxY - contentInset.bottom
        let reading = (visible.last { tops[$0 + 1] <= ceiling } ?? visible.last).map { ids[$0] }
        func beginning() -> CGFloat? { reading.flatMap { indexes[$0] }.map { tops[$0 + 1] - contentOffset.y } }
        let before = beginning()
        for (id, cell) in cells where !cell.hasKeyboard { recycle(id, cell) }
        heights.removeAll()
        place(from: 0)
        var isMissing = true
        for _ in 0..<5 where isMissing {
            if let before, let now = beginning() { contentOffset.y += now - before }
            isMissing = takeHeights(in: visible)
        }
        if let before, let now = beginning() { contentOffset.y += now - before }
    }

    private func place(from start: Int) {
        tops.removeLast(tops.count - min(start, tops.count - 1) - 1)
        tops.reserveCapacity(ids.count + 1)
        for index in (tops.count - 1)..<ids.count {
            let id = ids[index]
            if heights[id] == nil, let height = firstHeight(id) { heights[id] = height }
            tops.append(tops[index] + (heights[id] ?? Self.guess))
        }
        contentSize = CGSize(width: width, height: tops[ids.count])
        setNeedsLayout()
    }

    // MARK: Cells

    private func build(_ id: RowID) -> RowCell {
        hasBuilt = true
        let kind = kind(id), cell = pool[kind]?.popLast() ?? RowCell(kind: kind)
        fill(id, cell)
        cell.isHidden = false
        if cell.superview == nil { addSubview(cell) }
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
    private func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        func first(_ isPast: (Int) -> Bool) -> Int {
            var low = 0, high = ids.count
            while low < high {
                let middle = (low + high) / 2
                if isPast(middle) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let start = first { tops[$0 + 1] > top }
        return start..<max(start, first { tops[$0] >= bottom })
    }

    var visible: Range<Int> { rows(from: bounds.minY, to: bounds.maxY) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if width != bounds.width {
            let isFirst = width == 0  // nothing is being read yet: the list opens at its bottom
            width = bounds.width
            if isFirst { place(from: 0) } else { measureAgain() }
        }
        guard width > 0, !ids.isEmpty else { return }
        // A height that was only guessed changes which rows are on screen.
        for _ in 0..<5 where !takeHeights(in: visible) { break }
        for index in visible where tops[index + 1] > tops[index] && cells[ids[index]] == nil { _ = build(ids[index]) }
        let kept = bounds.insetBy(dx: 0, dy: -3 * bounds.height)
        for (id, cell) in cells {
            guard let index = indexes[id] else { continue }
            let rect = rect(at: index)
            if (rect.maxY < kept.minY || rect.minY > kept.maxY), !cell.hasKeyboard { recycle(id, cell) } else { cell.place(in: rect) }
        }
    }

    /// Takes the heights that are missing among these rows, without moving the others. False when none was.
    private func takeHeights(in range: Range<Int>) -> Bool {
        let missing = range.filter { heights[ids[$0]] == nil }
        guard let first = missing.first else { return false }
        let anchor = visible.last { heights[ids[$0]] != nil }, before = anchor.map { tops[$0] }
        for index in missing { heights[ids[index]] = measure(ids[index]) }
        place(from: first)
        if let anchor, let before, tops[anchor] != before { contentOffset.y += tops[anchor] - before }
        return true
    }

    /// Builds one of the rows that will come on screen, the closest first. False when they are all there.
    func prepareNext() -> Bool {
        defer { hasBuilt = false }
        guard !hasBuilt, width > 0, !ids.isEmpty else { return hasBuilt }
        let ahead = 1.5 * bounds.height, visible = visible
        let older = rows(from: bounds.maxY, to: bounds.maxY + ahead), newer = rows(from: bounds.minY - ahead, to: bounds.minY)
        func isMissing(_ index: Int) -> Bool { cells[ids[index]] == nil && (heights[ids[index]] ?? 1) > 0 }
        let goesDown = panGestureRecognizer.velocity(in: self).y > 0
        let candidates = [older.first { $0 >= visible.upperBound && isMissing($0) }, newer.last { $0 < visible.lowerBound && isMissing($0) }]
        guard let index = (goesDown ? candidates.reversed() : candidates).compactMap(\.self).first else { return false }
        if !takeHeights(in: index..<(index + 1)) { _ = build(ids[index]) }
        setNeedsLayout()
        return true
    }

    // MARK: Changes

    /// Changes rows without moving the highest one on screen. `growing` are those that grow by their end: the edge to keep is
    /// their beginning, the last one in a list upside down.
    func keepingPlace(growing: Set<RowID> = [], _ change: () -> Void) {
        func place(_ id: RowID) -> CGFloat? {
            guard let index = indexes[id] else { return nil }
            return (growing.contains(id) ? tops[index + 1] : tops[index]) - contentOffset.y
        }
        // The highest one that is still there afterwards.
        let before = visible.reversed().compactMap { index in place(ids[index]).map { (ids[index], $0) } }
        change()
        guard let (id, old) = before.first(where: { indexes[$0.0] != nil }), let new = place(id), new != old else { return }
        contentOffset.y += new - old
    }

    // MARK: Selection

    /// The view of SwiftUI where a passage is selected. Not a field of a card, where the user writes.
    var passageHolder: (any UIView & UITextInput)? {
        func holder(_ view: UIView) -> UIView? { view.isFirstResponder ? view : view.subviews.lazy.compactMap(holder).first }
        guard let found = cells.values.lazy.compactMap(holder).first as? any UIView & UITextInput, found.isEditable == false else { return nil }
        return found
    }

    /// The handles of a passage go over the rows around its own, which would take the finger. SwiftUI puts them beside the passage.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let holder = passageHolder, let row = holder.superview, !row.bounds.contains(convert(point, to: row)) {
            for view in row.subviews.reversed() where view !== holder {
                if let handle = view.hitTest(convert(point, to: view), with: event) { return handle }
            }
        }
        return super.hitTest(point, with: event)
    }

    // MARK: Accessibility

    /// The rows on screen, from top to bottom.
    override var accessibilityElements: [Any]? {
        get { visibleCells }
        set {}
    }

    override var automationElements: [Any]? {
        get { visibleCells }
        set {}
    }

    private var visibleCells: [RowCell] { visible.reversed().compactMap { cells[ids[$0]] } }

    /// A page at a time, with a little of the last one. Up goes to older rows, which are at the end of a list upside down.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard direction == .up || direction == .down else { return false }
        let page = (bounds.height - contentInset.top - contentInset.bottom) * 0.85
        let end = max(-contentInset.top, contentSize.height + contentInset.bottom - bounds.height), before = contentOffset.y
        contentOffset.y = min(max(before + (direction == .up ? page : -page), -contentInset.top), end)
        guard contentOffset.y != before else { return false }
        layoutIfNeeded()
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }
}

/// A row, the right way up.
final class RowCell: UIView {
    let kind: String
    private(set) var fills = 0
    private var content: (any UIView & UIContentView)?

    init(kind: String) {
        self.kind = kind
        super.init(frame: .zero)
        transform = CGAffineTransform(scaleX: 1, y: -1)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var safeAreaInsets: UIEdgeInsets { .zero }

    func fill(_ configuration: some UIContentConfiguration) {
        fills += 1
        if let content {
            content.configuration = configuration
        } else {
            let new = configuration.makeContentView()
            addSubview(new)
            content = new
        }
    }

    /// The user is typing in it: it must not become the row of another message, however far they scroll.
    var hasKeyboard: Bool {
        func holds(_ view: UIView) -> Bool { view.isFirstResponder || view.subviews.contains(where: holds) }
        return holds(self)
    }

    func fit(_ width: CGFloat) -> CGFloat {
        content?.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height ?? 0
    }

    func place(in rect: CGRect) {
        if bounds.size != rect.size { bounds.size = rect.size }
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        if center != middle { center = middle }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content?.frame = bounds
    }
}
