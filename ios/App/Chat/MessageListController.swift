import OSLog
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

    static let signposter = OSSignposter(subsystem: "suba", category: "chat")

    private let conversation: TrialConversation
    private let table = FlippedTableView(frame: .zero, style: .plain)
    private let composer: UIHostingController<ComposerView>
    private lazy var composerHeight = composer.view.heightAnchor.constraint(equalToConstant: 60)
    private let newestButton = UIButton(configuration: .glass())
    private let topShade = ShadeView(), bottomShade = ShadeView()
    /// Newest first: the first one is at the bottom of the screen.
    private var ids: [RowID] = []
    private var shown: Set<String> = []
    private lazy var link = CADisplayLink(target: self, selector: #selector(tick))
    private let haptic = UIImpactFeedbackGenerator(style: .soft)
    private var following = Following.newest
    /// Every height known so far. A row keeps its own when it comes back on screen.
    private var heights: [RowID: CGFloat] = [:]
    /// Cells built to be measured, that the table will ask for a few frames later.
    private var prepared: [(id: RowID, cell: UITableViewCell)] = []
    private var rowsChanged = false
    private var lastHiddenText: CFTimeInterval = 0
    private var opening: OSSignpostIntervalState?
    private var width: CGFloat = 0

    init(conversation: TrialConversation) {
        opening = Self.signposter.beginInterval("Open")
        self.conversation = conversation
        composer = UIHostingController(rootView: ComposerView(conversation: conversation) { _ in })
        super.init(nibName: nil, bundle: nil)
        composer.rootView = ComposerView(conversation: conversation) { [weak self] in self?.resizeComposer($0) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Views

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Palette.background)

        for kind in ["bubble", "paragraph", "heading", "list", "code", "table", "other"] {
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
        conversation.onChange = { [weak self] in self?.conversationChanged($0) }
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
        let insets = UIEdgeInsets(top: below + 4, left: 0, bottom: view.safeAreaInsets.top + 8, right: 0)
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
        conversation.onChange = nil
    }

    // MARK: Rows

    private func configuration(_ id: RowID, _ row: MessageRow) -> some UIContentConfiguration {
        UIHostingConfiguration {
            let view = MessageRowView(row: row, block: id.block, width: width) { [weak self] in self?.open($0) ?? .discarded }
            // These two have a state of their own, which a reused cell would give to another message.
            if ["code", "table"].contains(row.kind(id.block)) { view.id(id) } else { view }
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    private func open(_ link: URL) -> OpenURLAction.Result {
        if link == .pending { return .discarded }  // its address is still being written
        guard ["http", "https"].contains(link.scheme?.lowercased()) else { return .systemAction }
        present(SFSafariViewController(url: link), animated: true)
        return .handled
    }

    private func path(of id: RowID) -> IndexPath? {
        ids.firstIndex(of: id).map { IndexPath(row: $0, section: 0) }
    }

    /// Puts what is new at the bottom: messages, and blocks of the answer being written. The rest is not looked at.
    private func applyRows() {
        rowsChanged = false
        let recent = conversation.rows.prefix { !shown.contains($0.message.id) || $0 === conversation.writing }
        guard !recent.isEmpty else { return }
        let new = recent.flatMap(\.ids), messages = Set(recent.map(\.message.id))
        let old = Array(ids.prefix { messages.contains($0.message) })
        shown.formUnion(messages)
        let changes = new.difference(from: old)
        guard !changes.isEmpty else { return }
        guard !ids.isEmpty else {
            ids = new
            table.reloadData()
            return resume()
        }
        // A row that comes below the screen is measured now: guessed, it would move the text on the way back.
        if following == .nothing || table.contentOffset.y > bottom + 1 {
            for case .insert(_, let id, _) in changes { measure(id) }
        }
        keepingPlace {
            table.performBatchUpdates {
                ids.replaceSubrange(..<old.count, with: new)
                for change in changes {
                    switch change {
                    case .insert(let index, _, _): table.insertRows(at: [IndexPath(row: index, section: 0)], with: .none)
                    case .remove(let index, _, _): table.deleteRows(at: [IndexPath(row: index, section: 0)], with: .none)
                    }
                }
            }
        }
    }

    /// Changes rows without moving the highest one on screen. Its place is taken on the screen, not in the list: the table
    /// sometimes moves its offset too, sometimes not.
    private func keepingPlace(_ change: () -> Void) {
        let highest = table.indexPathsForVisibleRows?.last
        let id = highest.map { ids[$0.row] }
        // The row being written grows by its end: the edge to keep is its beginning, the last one in a list upside down.
        let isGrowing = highest == writingPath
        func place() -> CGFloat? {
            guard let id, let path = path(of: id) else { return nil }
            let row = table.rectForRow(at: path)
            return (isGrowing ? row.maxY : row.minY) - table.contentOffset.y
        }
        let before = place()
        UIView.performWithoutAnimation {
            change()
            table.layoutIfNeeded()
        }
        if let before, let after = place(), after != before { table.contentOffset.y += after - before }
    }

    /// Older rows go after the last one, out of sight: they can come during a scroll.
    private func applyOlderRows() {
        guard let last = ids.last, let index = conversation.rows.firstIndex(where: { $0.message.id == last.message }) else { return }
        let older = conversation.rows[(index + 1)...]
        guard !older.isEmpty else { return }
        shown.formUnion(older.map(\.message.id))
        UIView.performWithoutAnimation {
            table.performBatchUpdates {
                let start = ids.count
                ids += older.flatMap(\.ids)
                table.insertRows(at: (start..<ids.count).map { IndexPath(row: $0, section: 0) }, with: .none)
            }
        }
    }

    private func makeCell(_ id: RowID) -> UITableViewCell? {
        guard let row = conversation.row(id.message),
              let cell = table.dequeueReusableCell(withIdentifier: row.kind(id.block)) else { return nil }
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
        let new = row.ids
        var isTaller = false
        // Until the end, only what was the last block may have changed. The end may change any of them.
        for id in answer.isWriting ? ids.prefix(1) : new[...] where path(of: id) != nil {
            let before = heights[id]
            measure(id)
            if heights[id] != before { isTaller = true }
        }
        if ids.first != new.first {
            applyRows()
        } else if isTaller {
            keepingPlace { table.performBatchUpdates(nil) }
        }
    }

    private func conversationChanged(_ change: TrialConversation.Change) {
        switch change {
        case .sent:
            following = .answer
            rowsChanged = true
        case .rows:
            if following == .newest { following = .answer }
            rowsChanged = true
        case .older:
            return applyOlderRows()
        case .text:
            break
        }
        resume()
    }

    // MARK: Moving

    private var isHeld: Bool { table.isTracking || table.isDragging || table.isDecelerating }
    private var bottom: CGFloat { -table.contentInset.top }

    /// The end of the answer being written, which is where it grows.
    private var writingPath: IndexPath? {
        conversation.writing?.ids.first.flatMap(path)
    }

    private var isWritingVisible: Bool {
        writingPath.map { table.indexPathsForVisibleRows?.contains($0) == true } ?? false
    }

    private func resume() {
        if link.isPaused { link.isPaused = false }
    }

    @objc private func tick() {
        if let opening, !ids.isEmpty {  // the frame before this one was the first with messages
            Self.signposter.endInterval("Open", opening)
            self.opening = nil
        }
        // Under a finger, nothing changes. What came in the meantime waits for the list to stop.
        guard !isHeld else { return }
        let seconds = link.targetTimestamp - link.timestamp
        if rowsChanged { applyRows() }
        var isBusy = false
        if let row = conversation.writing, let answer = row.answer {
            isBusy = answer.isBehind
            let isVisible = isWritingVisible
            // Below the screen, the text comes at once, now and then: it is there when the user scrolls down to it.
            if isVisible || (isBusy && link.timestamp - lastHiddenText > 0.3) {
                if !isVisible { lastHiddenText = link.timestamp }
                if answer.advance(seconds, animated: isVisible && !UIAccessibility.isReduceMotionEnabled) {
                    fitWritingRows(row, answer)
                    isBusy = true
                }
                if !answer.isWriting { answerEnded() }
            }
        }
        if glide(seconds) { isBusy = true }
        if !isBusy { link.isPaused = true }
    }

    private func answerEnded() {
        conversation.answerShown()
        if following == .answer { following = table.contentOffset.y > bottom + 1 ? .nothing : .newest }
        if view.window != nil, UIApplication.shared.applicationState == .active { haptic.impactOccurred() }
    }

    /// Where the list goes by itself.
    private var target: CGFloat? {
        switch following {
        case .nothing: return nil
        case .newest: return bottom
        case .answer:
            guard let first = ids.first, let path = path(of: RowID(message: first.message, block: 0)) else { return nil }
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
        if indexPath.row > ids.count - 120 { conversation.loadOlder() }
        if indexPath == writingPath { resume() }
    }

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        for path in indexPaths where path.row < ids.count {
            conversation.row(ids[path.row].message)?.prepare(ids[path.row].block)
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
