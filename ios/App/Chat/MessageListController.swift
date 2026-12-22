import SafariServices
import SubaCore
import SubaUI
import SwiftUI
import UIKit

/// The messages of a conversation. Two rules make it calm:
///
/// - What is being read never moves when rows grow or come: `keepingPlace` makes up for it in the same frame.
/// - Only `glide` moves the list by itself, a little at each frame, towards the place that `following` asks for.
final class MessageListController: UIViewController {
    private enum Following {
        /// The answer being written, until its first line reaches the top of the screen.
        case answer
        /// The very bottom, because the user went there.
        case newest
        /// Nothing: the user is reading.
        case nothing
    }

    let model: ChatModel
    private let table = FlippedTableView(frame: .zero, style: .plain)
    private let composer: UIHostingController<ComposerView>
    private lazy var composerHeight = composer.view.heightAnchor.constraint(equalToConstant: 60)
    private let newestButton = UIButton(configuration: .glass())
    private let topShade = ShadeView(), bottomShade = ShadeView()
    /// Newest first: the first one is at the bottom of the screen.
    private var ids: [RowID] = []
    private lazy var link = CADisplayLink(target: self, selector: #selector(tick))
    private let haptic = UIImpactFeedbackGenerator(style: .soft)
    private var following = Following.newest
    /// Every height known so far. A row keeps its own when it comes back on screen.
    private var heights: [RowID: CGFloat] = [:]
    /// Cells built to be measured, that the table will ask for a few frames later.
    private var prepared: [(id: RowID, cell: UITableViewCell)] = []
    private var rowsChanged = false
    /// Rows with another content, whose height has to be taken again.
    private var changed: Set<RowID> = []
    private var lastHiddenText: CFTimeInterval = 0
    private var width: CGFloat = 0

    init(model: ChatModel) {
        self.model = model
        composer = UIHostingController(rootView: ComposerView(model: model) { _ in })
        super.init(nibName: nil, bundle: nil)
        composer.rootView = ComposerView(model: model) { [weak self] in self?.resizeComposer($0) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Views

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.background)

        for kind in MessageRow.kinds {
            table.register(FlippedCell.self, forCellReuseIdentifier: kind)
        }
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.allowsSelection = false
        table.scrollsToTop = false  // the top of the table is the bottom of the screen
        table.keyboardDismissMode = .interactive
        table.contentInsetAdjustmentBehavior = .never
        table.estimatedRowHeight = 60
        // Left to itself, the table follows a growing cell late, over the rows around it: `fitWritingRows` does it instead.
        table.selfSizingInvalidation = .disabled
        table.topEdgeEffect.isHidden = true
        table.bottomEdgeEffect.isHidden = true
        table.accessibilityIdentifier = "messages"
        table.delegate = self
        table.dataSource = self
        table.prefetchDataSource = self

        composer.view.backgroundColor = .clear
        composer.safeAreaRegions = []

        newestButton.configuration?.image = UIImage(systemName: "chevron.down")
        newestButton.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 17, weight: .semibold)
        newestButton.configuration?.cornerStyle = .capsule
        newestButton.tintColor = UIColor(Palette.text)
        newestButton.accessibilityLabel = String(localized: "Aller au dernier message")
        newestButton.addAction(UIAction { [unowned self] _ in goToNewest() }, for: .primaryActionTriggered)
        newestButton.alpha = 0

        addChild(composer)
        topShade.isAtTop = true
        for child in [table, topShade, bottomShade, newestButton, composer.view!] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        composer.didMove(toParent: self)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            composerHeight,
            topShade.topAnchor.constraint(equalTo: view.topAnchor),
            topShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topShade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topShade.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShadeView.softness),
            bottomShade.topAnchor.constraint(equalTo: composer.view.topAnchor, constant: 4 - ShadeView.softness),
            bottomShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomShade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomShade.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            newestButton.widthAnchor.constraint(equalToConstant: 44),
            newestButton.heightAnchor.constraint(equalToConstant: 44),
            newestButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            newestButton.bottomAnchor.constraint(equalTo: composer.view.topAnchor, constant: -8),
        ])

        link.add(to: .main, forMode: .common)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.isPaused = true
        model.onChange = { [weak self] in self?.modelChanged($0) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in self.measureAgain() }
    }

    /// The size of the text changed: no height is right any more.
    private func measureAgain() {
        heights.removeAll()
        prepared.removeAll()
        table.reloadData()
    }

    private func resizeComposer(_ height: CGFloat) {
        guard height != composerHeight.constant else { return }
        composerHeight.constant = height
        guard view.window != nil else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            self.view.layoutIfNeeded()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeUnderBars()
        if width != view.bounds.width {  // rows are as tall as the width makes them: never before it is known
            width = view.bounds.width
            heights.removeAll()
            applyRows()
        }
    }

    private func placeUnderBars() {
        let below = view.bounds.height - composer.view.frame.minY
        let insets = UIEdgeInsets(top: below + 12, left: 0, bottom: view.safeAreaInsets.top + 8, right: 0)
        guard insets != table.contentInset else { return }
        // What is above the keyboard rises with it, wherever the user is reading. A finger that closes it moves the list alone.
        let offset = table.contentOffset.y + table.contentInset.top - insets.top
        // An answer that stopped under the title would come back there, away from the keyboard.
        if following == .answer, let target, target > bottom + 1, abs(target - table.contentOffset.y) < 1 { following = .nothing }
        table.contentInset = insets
        table.verticalScrollIndicatorInsets = insets
        if !table.isTracking { table.contentOffset.y = offset }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        resume()
    }

    /// The link holds its target: without this, a closed conversation would never go away.
    func close() {
        link.invalidate()
        model.close()
    }

    // MARK: Rows

    private func configuration(_ id: RowID, _ row: MessageRow) -> some UIContentConfiguration {
        UIHostingConfiguration {
            let view = MessageRowView(row: row, part: id.part, width: width, model: model) { [weak self] in
                self?.open($0) ?? .discarded
            } onResize: { [weak self] in
                self?.resized(id, $0)
            }
            // These have a state of their own, which a reused cell would give to another message.
            if ["code", "table", "part"].contains(row.kind(id.part)) { view.id(id) } else { view }
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    /// A card unfolded, or a field in it grew. What is under it moves, not what is above.
    private func resized(_ id: RowID, _ height: CGFloat) {
        guard let known = heights[id], abs(known - height) > 0.5, path(of: id) != nil else { return }
        guard !isHeld else {
            changed.insert(id)
            rowsChanged = true
            return
        }
        heights[id] = height
        if following != .nothing, table.indexPathsForVisibleRows?.last.map({ ids[$0.row] }) != id { following = .nothing }
        keepingPlace(growing: [id]) { table.performBatchUpdates(nil) }
    }

    private func open(_ link: URL) -> OpenURLAction.Result {
        if link == .pending { return .discarded }  // its address is still being written
        guard ["http", "https"].contains(link.scheme?.lowercased()) else { return .systemAction }
        present(SFSafariViewController(url: link), animated: true)
        return .handled
    }

    // For the menu of a message.

    func message(at path: IndexPath) -> String? {
        path.row < ids.count ? ids[path.row].message : nil
    }

    func visibleCells(of message: String) -> [UITableViewCell] {
        (table.indexPathsForVisibleRows ?? []).filter { ids[$0.row].message == message }.compactMap(table.cellForRow)
    }

    /// Between the title and the field.
    var readingArea: CGRect {
        let top = view.safeAreaInsets.top
        return CGRect(x: 0, y: top, width: view.bounds.width, height: composer.view.frame.minY - top)
    }

    private func path(of id: RowID) -> IndexPath? {
        ids.firstIndex(of: id).map { IndexPath(row: $0, section: 0) }
    }

    /// Puts the rows in line with the model. Only what differs is looked at: usually the bottom.
    private func applyRows() {
        let changed = changed
        (rowsChanged, self.changed) = (false, [])
        let new = model.rows.flatMap(\.ids)
        guard !ids.isEmpty else {
            ids = new
            table.reloadData()
            return resume()
        }
        let start = zip(ids, new).prefix { $0 == $1 }.count
        let end = zip(ids[start...].reversed(), new[start...].reversed()).prefix { $0 == $1 }.count
        let changes = Array(new[start..<(new.count - end)]).difference(from: Array(ids[start..<(ids.count - end)]))
        guard !changes.isEmpty || !changed.isEmpty else { return }
        for id in changed { heights[id] = nil }
        keepingPlace(growing: changed) {
            table.performBatchUpdates {
                ids = new
                for change in changes {
                    switch change {
                    case .insert(let index, _, _): table.insertRows(at: [IndexPath(row: start + index, section: 0)], with: .none)
                    case .remove(let index, let id, _):
                        table.deleteRows(at: [IndexPath(row: start + index, section: 0)], with: .none)
                        prepared.removeAll { $0.id == id }
                    }
                }
            }
            // A row that comes below the screen is measured now: guessed, it would move the text on the way back.
            let last = table.indexPathsForVisibleRows?.last?.row ?? 0
            var isMeasured = false
            for case .insert(let index, let id, _) in changes where start + index <= last { measure(id); isMeasured = true }
            for id in changed where path(of: id).map({ $0.row <= last }) == true { measure(id); isMeasured = true }
            if isMeasured { table.performBatchUpdates(nil) }
        }
    }

    /// Changes rows without moving the highest one on screen. Its place is taken on the screen, not in the list: the table
    /// sometimes moves its offset too, sometimes not.
    private func keepingPlace(growing: Set<RowID> = [], _ change: () -> Void) {
        // The highest one that is still there afterwards.
        let visible = (table.indexPathsForVisibleRows ?? []).reversed().map { ids[$0.row] }
        let growing = growing.union(model.writing.map { [$0.writingID] } ?? [])
        // A row that grows does so by its end: the edge to keep is its beginning, the last one in a list upside down.
        func place(_ id: RowID) -> CGFloat? {
            guard let path = path(of: id) else { return nil }
            let row = table.rectForRow(at: path)
            return (growing.contains(id) ? row.maxY : row.minY) - table.contentOffset.y
        }
        let before = visible.compactMap { id in place(id).map { (id, $0) } }
        UIView.performWithoutAnimation {
            change()
            table.layoutIfNeeded()
        }
        guard let (id, old) = before.first(where: { path(of: $0.0) != nil }), let new = place(id), new != old else { return }
        table.contentOffset.y += new - old
    }

    /// Older rows go after the last one, out of sight: they can come during a scroll.
    private func applyOlderRows() {
        let new = model.rows.flatMap(\.ids)
        guard !ids.isEmpty, new.count > ids.count, new.starts(with: ids) else {
            rowsChanged = true
            return resume()
        }
        UIView.performWithoutAnimation {
            table.performBatchUpdates {
                let start = ids.count
                ids = new
                table.insertRows(at: (start..<ids.count).map { IndexPath(row: $0, section: 0) }, with: .none)
            }
        }
    }

    private func makeCell(_ id: RowID) -> UITableViewCell? {
        guard let row = model.row(id.message),
              let cell = table.dequeueReusableCell(withIdentifier: row.kind(id.part)) else { return nil }
        cell.contentConfiguration = configuration(id, row)
        return cell
    }

    private func measure(_ id: RowID) {
        let shown = path(of: id).flatMap(table.cellForRow)
        guard let cell = shown ?? prepared.first(where: { $0.id == id })?.cell ?? makeCell(id) else { return }
        if shown == nil {
            prepared.removeAll { $0.id == id }
            prepared = prepared.suffix(3) + [(id, cell)]
        }
        heights[id] = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height
    }

    /// Gives the rows of the answer the height of their text, and a row to each new block.
    private func fitWritingRows(_ row: MessageRow, _ answer: AnswerText) {
        let end = row.writingID
        var isTaller = false
        // Until the end, only what was the last block may have changed. The end may change any of them.
        let touched = answer.isWriting ? Array(ids.lazy.filter(\.isText).prefix(1)) : row.ids
        for id in touched where path(of: id) != nil {
            let before = heights[id]
            measure(id)
            if heights[id] != before { isTaller = true }
        }
        if path(of: end) == nil || !answer.isWriting {
            applyRows()
        }
        if !answer.isWriting {
            // A cell follows its row one frame later. Until now the next frame made up for it: here is one more, or the last
            // line of a table could be missing from its height.
            changed.formUnion((table.indexPathsForVisibleRows ?? []).map { ids[$0.row] }.filter { $0.message == row.id })
            rowsChanged = true
        }
        if isTaller {
            keepingPlace { table.performBatchUpdates(nil) }
        }
    }

    private func modelChanged(_ change: ChatModel.Change) {
        switch change {
        case .sent:
            following = .answer
            rowsChanged = true
        case .rows(let changed):
            if following == .newest { following = .answer }
            self.changed.formUnion(changed)
            rowsChanged = true
        case .older:
            return applyOlderRows()
        case .text:
            break
        case .reveal(let message):
            return reveal(message)
        }
        resume()
    }

    /// The beginning of this message, near the top of the screen.
    private func reveal(_ message: String) {
        applyRows()
        guard let row = ids.lastIndex(where: { $0.message == message }) else { return }
        following = .nothing
        let path = IndexPath(row: row, section: 0)
        for _ in 0..<2 {  // the rows on the way had a guessed height the first time
            table.scrollToRow(at: path, at: .bottom, animated: false)
            table.layoutIfNeeded()
        }
    }

    // MARK: Moving

    private var isHeld: Bool { table.isTracking || table.isDragging || table.isDecelerating }
    private var bottom: CGFloat { -table.contentInset.top }

    /// The end of the answer being written, which is where it grows.
    private var writingPath: IndexPath? {
        model.writing.flatMap { path(of: $0.writingID) }
    }

    private var isWritingVisible: Bool {
        writingPath.map { table.indexPathsForVisibleRows?.contains($0) == true } ?? false
    }

    private func resume() {
        if link.isPaused { link.isPaused = false }
    }

    @objc private func tick() {
        if let opening = model.opening, !ids.isEmpty {  // the frame before this one was the first with messages
            ChatModel.signposter.endInterval("Open", opening)
            model.opening = nil
        }
        // Under a finger, nothing changes. What came in the meantime waits for the list to stop.
        guard !isHeld else { return }
        let seconds = link.targetTimestamp - link.timestamp
        if rowsChanged { applyRows() }
        var isBusy = false
        if let row = model.writing, let answer = row.answer {
            isBusy = answer.isBehind
            let isVisible = isWritingVisible
            // Below the screen, the text comes at once, now and then: it is there when the user scrolls down to it.
            if isVisible || (isBusy && link.timestamp - lastHiddenText > 0.3) {
                if !isVisible { lastHiddenText = link.timestamp }
                if answer.advance(seconds, animated: isVisible && !UIAccessibility.isReduceMotionEnabled) {
                    fitWritingRows(row, answer)
                    isBusy = true
                }
                if !answer.isWriting { answerEnded(row) }
            }
        }
        if glide(seconds) { isBusy = true }
        if !isBusy { link.isPaused = true }
    }

    private func answerEnded(_ row: MessageRow) {
        if following == .answer { following = table.contentOffset.y > bottom + 1 ? .nothing : .newest }
        model.answerShown(row)
        if view.window != nil, UIApplication.shared.applicationState == .active, Preferences.hasHaptics { haptic.impactOccurred() }
    }

    /// Where the list goes by itself.
    private var target: CGFloat? {
        switch following {
        case .nothing: return nil
        case .newest: return bottom
        case .answer:
            // The beginning of the newest message.
            guard let first = ids.first else { return nil }
            let path = IndexPath(row: ids.prefix { $0.message == first.message }.count - 1, section: 0)
            return max(bottom, table.rectForRow(at: path).maxY - table.bounds.height + table.contentInset.bottom)
        }
    }

    /// Takes the list closer to its target. False once it is there.
    private func glide(_ seconds: Double) -> Bool {
        guard let target else { return false }
        let distance = target - table.contentOffset.y
        guard abs(distance) > 0.3, !UIAccessibility.isReduceMotionEnabled else {
            if distance != 0 { table.contentOffset.y = target }
            return false
        }
        // Far away, crossing every message would be slow to draw and dizzying: start from one screen away.
        let screen = table.bounds.height
        if abs(distance) > 2 * screen { table.contentOffset.y = target - (distance > 0 ? screen : -screen) }
        table.contentOffset.y += (target - table.contentOffset.y) * (1 - exp(-seconds / 0.085))
        return true
    }

    private func goToNewest() {
        table.setContentOffset(table.contentOffset, animated: false)  // stops a throw
        following = .newest
        resume()
    }

    private func showNewestButton() {
        let isShown = table.contentOffset.y - bottom > 160
        guard (newestButton.alpha == 1) != isShown else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.newestButton.alpha = isShown ? 1 : 0
            self.newestButton.transform = isShown ? .identity : CGAffineTransform(scaleX: 0.8, y: 0.8)
        }
    }
}

extension MessageListController: UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { ids.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let id = ids[indexPath.row]
        if let index = prepared.firstIndex(where: { $0.id == id }) { return prepared.remove(at: index).cell }
        return makeCell(id) ?? UITableViewCell()
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        heights[ids[indexPath.row]] ?? UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        heights[ids[indexPath.row]] ?? tableView.estimatedRowHeight
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        heights[ids[indexPath.row]] = cell.bounds.height
        if indexPath.row > ids.count - 120 { model.loadOlder() }
        if indexPath == writingPath { resume() }
    }

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        for path in indexPaths where path.row < ids.count {
            model.row(ids[path.row].message)?.prepare(ids[path.row].part)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        showNewestButton()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        following = .nothing
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { listStopped() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        listStopped()
    }

    private func listStopped() {
        if table.contentOffset.y - bottom < 12 { following = .newest }
        resume()
    }
}

extension RowID {
    fileprivate var isText: Bool {
        if case .text = part { true } else { false }
    }
}

/// The messages fade under the title and under the field, where the mockup has a plain background.
private final class ShadeView: UIView {
    static let softness: CGFloat = 16

    var isAtTop = false
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ShadeView, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layer = layer as? CAGradientLayer else { return }
        let color = UIColor(Palette.background).resolvedColor(with: traitCollection)
        let colors = [color, color, color.withAlphaComponent(0)].map(\.cgColor)
        layer.colors = isAtTop ? colors : colors.reversed()
        let soft = min(Self.softness / max(bounds.height, 1), 1)
        layer.locations = (isAtTop ? [0, 1 - soft, 1] : [0, soft, 1]) as [NSNumber]
    }
}
