import SafariServices
import SubaCore
import SubaUI
import SwiftUI
import UIKit

/// The messages of a conversation. Three rules make it calm:
///
/// - What is being read never moves when rows grow or come: `RowList` makes up for it in the same frame.
/// - Each frame does one small thing: a row to measure, a piece of text, or a row to build ahead of the scroll.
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
    let list = RowList()
    private let composer: UIHostingController<ComposerView>
    private lazy var shadeTop = bottomShade.topAnchor.constraint(equalTo: composer.view.topAnchor, constant: 48 - ShadeView.softness)
    private lazy var composerHeight = composer.view.heightAnchor.constraint(equalToConstant: 60)
    /// Only when `keyboardLayoutGuide` missed the keyboard.
    private lazy var aboveKeyboard = composer.view.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)
    /// Where iOS last said that it is.
    private var keyboard: CGRect?
    private let newestButton = UIButton(configuration: .glass())
    private let topShade = ShadeView(), bottomShade = ShadeView()
    private lazy var link = CADisplayLink(target: self, selector: #selector(tick))
    private let haptic = UIImpactFeedbackGenerator(style: .soft)
    private var following = Following.newest
    private var pace = Glide()
    private var rowsChanged = false
    /// The messages where something that was said becomes a step.
    private var folding: Set<String> = []
    /// The size of the text is another one. The cells know it one frame later, and only then can they be measured.
    private var textChanged = false
    /// Rows with another content, whose height has to be taken again, in this order.
    private var unfitted: [RowID] = []
    /// An answer is over, and its last heights are still to come: only then is it known where the list stays.
    private var isEnding = false
    /// The last message that the list knows of.
    private var newest: String?
    /// The end of an answer was felt.
    private var ended: String?

    init(model: ChatModel) {
        self.model = model
        newest = model.newest
        composer = UIHostingController(rootView: ComposerView(model: model, onResize: { _ in }, onPlaceEngine: { _ in }))
        super.init(nibName: nil, bundle: nil)
        composer.rootView = ComposerView(
            model: model, onResize: { [weak self] in self?.resizeComposer($0) }, onPlaceEngine: { [weak self] in self?.shadeTop.constant = $0 + 8 - ShadeView.softness })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Views

    override func viewDidLoad() {
        super.viewDidLoad()
        let background = model.isIncognito ? Palette.incognito : Palette.background
        view.backgroundColor = UIColor(background)
        (topShade.background, bottomShade.background) = (background, background)

        list.kind = { [unowned self] in model.row($0.message)?.kind($0.part) ?? "" }
        list.fill = { [unowned self] id, cell in
            if let row = model.row(id.message) { cell.fill(configuration(id, row)) }
        }
        // The rows that wait for the text of an answer. Those that have some get their height from `fitNextRow`.
        list.firstHeight = { [unowned self] id in
            model.row(id.message)?.waitsForText(id.part) == true ? 0 : nil
        }
        list.keyboardDismissMode = .interactive
        list.panGestureRecognizer.addTarget(self, action: #selector(fingerMoved))
        list.topEdgeEffect.isHidden = true
        list.bottomEdgeEffect.isHidden = true
        list.accessibilityIdentifier = "messages"
        list.delegate = self
        list.addInteraction(UIContextMenuInteraction(delegate: self))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        press.minimumPressDuration = 0.25  // before the selection
        for gesture in [tap, press] {
            (gesture.cancelsTouchesInView, gesture.delegate) = (false, self)
            list.addGestureRecognizer(gesture)
        }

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
        for child in [list, topShade, bottomShade, newestButton, composer.view!] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        composer.didMove(toParent: self)
        let restingBottom = composer.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        restingBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: view.topAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.view.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
            restingBottom,
            composerHeight,
            topShade.topAnchor.constraint(equalTo: view.topAnchor),
            topShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topShade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topShade.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ShadeView.softness),
            shadeTop,
            bottomShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomShade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomShade.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            newestButton.widthAnchor.constraint(equalToConstant: 44),
            newestButton.heightAnchor.constraint(equalToConstant: 44),
            newestButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            newestButton.bottomAnchor.constraint(equalTo: composer.view.topAnchor, constant: -8),
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardMoved), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appIsBack), name: UIApplication.didBecomeActiveNotification, object: nil)
        link.add(to: .main, forMode: .common)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.isPaused = true
        model.onChange = { [weak self] in self?.modelChanged($0) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.textChanged = true
            self.resume()
        }
    }

    /// UIKit does not move its guide for a field that is in a row of the list, nor when the keyboard comes back as a page closes.
    /// It is still the guide that follows a finger.
    @objc private func keyboardMoved(_ note: Notification) {
        keyboard = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        let curve = note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
        followKeyboard(note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25, .init(rawValue: curve << 16))
    }

    /// After an alert of iOS, the keyboard is there again, without a word, and the guide has gone down.
    @objc private func appIsBack() { followKeyboard(0.25) }

    /// How far above the bottom the composer has to be, when the guide is under the keyboard. Null when it follows it. Once
    /// `aboveKeyboard` holds the composer, the guide seems right: it is only let go when the keyboard leaves.
    private var missedKeyboard: CGFloat? {
        guard let top = keyboardTop else { return nil }
        let isMissed = aboveKeyboard.isActive || view.keyboardLayoutGuide.layoutFrame.minY > top + 1
        return isMissed && top < view.bounds.maxY - 1 ? top - view.bounds.maxY : nil
    }

    private var keyboardTop: CGFloat? {
        guard let keyboard, let window = view.window else { return nil }
        return view.convert(keyboard, from: window.screen.coordinateSpace).minY
    }

    /// A finger that goes down over the keyboard takes it along, and the composer with it. The guide does it, once nothing else
    /// holds the composer; when it really missed the keyboard, the finger tells where that is.
    @objc private func fingerMoved(_ pan: UIPanGestureRecognizer) {
        guard aboveKeyboard.isActive, let top = keyboardTop else { return }
        if pan.state == .began {
            aboveKeyboard.isActive = false
            view.layoutIfNeeded()
            guard view.keyboardLayoutGuide.layoutFrame.minY > top + 1 else { return }
            aboveKeyboard.isActive = true
        }
        guard pan.state == .began || pan.state == .changed else { return }
        aboveKeyboard.constant = min(max(top, pan.location(in: view).y) - view.bounds.maxY, 0)
        view.layoutIfNeeded()
    }

    private func followKeyboard(_ seconds: Double, _ curve: UIView.AnimationOptions = []) {
        // By then the guide has moved, if it does.
        DispatchQueue.main.async { [self] in
            let missed = missedKeyboard
            guard missed != nil || aboveKeyboard.isActive else { return }
            if let missed { aboveKeyboard.constant = missed }
            aboveKeyboard.isActive = missed != nil
            UIView.animate(withDuration: seconds, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, curve]) { self.view.layoutIfNeeded() }
        }
    }

    private func resizeComposer(_ height: CGFloat) {
        guard height != composerHeight.constant else { return }
        composerHeight.constant = height
        guard view.window != nil else { return }
        // The first time it has no place yet, and would fly there from the top of the screen. It is still laid out now: its field
        // takes the keyboard from the one that it replaces, which would otherwise close it on its way out.
        guard !composer.view.frame.isEmpty else { return UIView.performWithoutAnimation { view.layoutIfNeeded() } }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            self.view.layoutIfNeeded()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The guide also goes down when the tabs are laid out again. Not under a finger, which it follows as it closes the keyboard.
        if !list.isTracking, let missed = missedKeyboard, !aboveKeyboard.isActive || aboveKeyboard.constant != missed { followKeyboard(0.25) }
        placeUnderBars()
        if list.ids.isEmpty {  // rows are as tall as the width makes them: never before it is known
            applyRows()
            resume()
        }
    }

    private func placeUnderBars() {
        let below = view.bounds.height - composer.view.frame.minY
        let insets = UIEdgeInsets(top: below + 12, left: 0, bottom: view.safeAreaInsets.top + 8, right: 0)
        guard insets != list.contentInset else { return }
        // What is above the keyboard rises with it, wherever the user is reading. A finger that closes it moves the list alone.
        let offset = list.contentOffset.y + list.contentInset.top - insets.top
        // An answer that stopped under the title would come back there, away from the keyboard.
        if following == .answer, let target, target > bottom + 1, abs(target - list.contentOffset.y) < 1 { following = .nothing }
        list.contentInset = insets
        list.verticalScrollIndicatorInsets = insets
        if !list.isTracking { list.contentOffset.y = offset }
        // What hid the end, such as the bars of the sub-agents, is gone: the next answer comes by itself, and has to show.
        if following == .nothing, list.contentOffset.y <= bottom + 1 { following = .newest }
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
            let view = MessageRowView(row: row, part: id.part, width: view.bounds.width, model: model) { [weak self] in
                self?.open($0) ?? .discarded
            } onResize: { [weak self] in
                self?.resized(id, $0)
            }
            // These have a state of their own, which a reused cell would give to another message.
            FromTheTop { if ["code", "table", "part"].contains(row.kind(id.part)) { view.id(id) } else { view } }
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    /// A card unfolded, or a field in it grew. What is under it moves, not what is above.
    private func resized(_ id: RowID, _ height: CGFloat) {
        guard let known = list.height(of: id), abs(known - height) > 0.5 else { return }
        guard !isHeld else {
            unfitted.append(id)
            return
        }
        // Unfolded by the user, it is what they look at. A height that settles by a point is not, nor a card that was answered.
        if id.folds, let row = model.row(id.message), row.isTouched { (row.isTouched, following) = (false, .nothing) }
        list.keepingPlace(growing: [id]) { list.setHeight(height, of: id) }
        resume()
    }

    private func open(_ link: URL) -> OpenURLAction.Result {
        if link == .pending { return .discarded }  // its address is still being written
        guard ["http", "https"].contains(link.scheme?.lowercased()) else { return .systemAction }
        present(SFSafariViewController(url: link), animated: true)
        return .handled
    }

    // For the menu of a message.

    /// Not on a card, whose fields have a menu of their own, nor on a wave, which says nothing of the message.
    func message(at point: CGPoint) -> String? {
        guard let id = list.visible.first(where: { list.rect(at: $0).contains(point) }).map({ list.ids[$0] }) else { return nil }
        switch id.part {
        case .block, .wave: return nil
        default: return id.message
        }
    }

    func visibleCells(of message: String) -> [UIView] {
        list.visible.map { list.ids[$0] }.filter { $0.message == message && $0.part != .wave }.compactMap(list.cell)
    }

    /// Between the title and the field.
    var readingArea: CGRect {
        let top = view.safeAreaInsets.top
        return CGRect(x: 0, y: top, width: view.bounds.width, height: composer.view.frame.minY - top)
    }

    /// Puts the rows in line with the model.
    private func applyRows() {
        rowsChanged = false
        list.keepingPlace(growing: Set(unfitted)) { list.set(model.ids, forgetting: Set(unfitted)) }
    }

    /// Older rows go after the last one, out of sight: they can come during a scroll.
    private func applyOlderRows() {
        let new = model.ids
        if isHeld, !new.starts(with: list.ids) { rowsChanged = true } else { list.keepingPlace { list.set(new) } }
        resume()
    }

    /// Gives the next row that changed the height of its content. False when they all have it.
    private func fitNextRow() -> Bool {
        while !unfitted.isEmpty {
            let id = unfitted.removeFirst()
            guard list.index(of: id) != nil else { continue }
            let height = model.row(id.message)?.isEmpty(id.part) == true ? 0 : list.measure(id)
            guard height != list.height(of: id) else { return true }
            list.keepingPlace(growing: [id]) { list.setHeight(height, of: id) }
            return true
        }
        return false
    }

    /// What was just said goes from the answer to its steps, which draw it in the same way: all in one frame, and from the beginning of
    /// the message, so that it does not move.
    private func fold() {
        for message in folding {
            guard let row = model.row(message) else { continue }
            func beginning() -> CGFloat? { list.ids.lastIndex { $0.message == message && $0.part != .wave }.map { list.rect(at: $0).maxY } }
            let before = beginning()
            model.fold(row)
            list.set(model.ids)
            for id in row.ids where id.isText || id.part == .work {
                list.setHeight(row.isEmpty(id.part) ? 0 : list.measureNow(id), of: id)
            }
            if let before, let now = beginning() { list.contentOffset.y += now - before }
        }
        folding = []
    }

    private func fitLater(_ new: [RowID]) {
        unfitted += new.filter { !unfitted.contains($0) }
    }

    /// The text of the answer that comes on screen, a little at each frame.
    private func write(_ row: MessageRow, _ answer: AnswerText, _ seconds: Double) -> Bool {
        let hasMoved: Bool
        if isWritingVisible {
            hasMoved = answer.advance(seconds, animated: !UIAccessibility.isReduceMotionEnabled)
        } else if answer.isBehind, list.contentOffset.y - bottom < room {
            hasMoved = answer.catchUp()
        } else {
            if answer.isOver { feelEnd(row) }
            return false  // far below the screen: it waits until the user comes closer
        }
        guard hasMoved else { return answer.isBehind }
        if list.index(of: row.writingID) == nil || !answer.isWriting { applyRows() }
        fitLater(answer.takeChanged().sorted().map { RowID(message: row.id, part: .text($0)) })
        if !answer.isWriting { answerEnded(row) }
        return true
    }

    /// How far below the screen the text of an answer is made ready. All of it for VoiceOver, which reads ahead.
    private var room: CGFloat {
        UIAccessibility.isVoiceOverRunning ? .greatestFiniteMagnitude : 3 * list.bounds.height
    }

    private func modelChanged(_ change: ChatModel.Change) {
        switch change {
        case .sent:
            following = .answer
            // An answer that was not read to its end is not the last one any more: the rest of it shows at once.
            for row in model.rows.prefix(40) where row !== model.writing && row.isWriting && row.answer?.isOver == true {
                row.answer?.catchUp(.max)
                fitLater(row.ids.filter { list.cell(of: $0) != nil })
            }
            rowsChanged = true
        case .rows(let changed):
            // Only for a message that has just come: the user may have gone to the bottom to see the end of the last one.
            if following == .newest, model.newest != newest { following = .answer }
            fitLater(list.ids.filter(changed.contains))
            rowsChanged = true
        case .older:
            return applyOlderRows()
        case .text:
            return resume()
        case .reveal(let message):
            return reveal(message)
        case .folding(let message):
            folding.insert(message)
            return resume()
        }
        newest = model.newest
        resume()
    }

    /// The beginning of this message, near the top of the screen.
    private func reveal(_ message: String) {
        applyRows()
        following = .nothing
        let shown = model.holder(of: message)
        for _ in 0..<3 {  // the rows on the way had a guessed height the first time
            guard let row = list.ids.lastIndex(where: { $0.message == shown }) else { return }
            let top = list.rect(at: row).maxY + list.contentInset.bottom - list.bounds.height
            list.contentOffset.y = max(bottom, top)
            list.layoutIfNeeded()
        }
        resume()
    }

    // MARK: Moving

    private var isHeld: Bool { list.isTracking || list.isDragging || list.isDecelerating }
    private var bottom: CGFloat { -list.contentInset.top }

    private var isWritingVisible: Bool {
        guard let index = model.writing.flatMap({ list.index(of: $0.writingID) }) else { return false }
        let rect = list.rect(at: index)
        return rect.minY < list.bounds.maxY && rect.maxY >= list.bounds.minY
    }

    private func resume() {
        if link.isPaused { link.isPaused = false }
    }

    @objc private func tick() {
        if let opening = model.opening, !list.ids.isEmpty {  // the frame before this one was the first with messages
            ChatModel.signposter.endInterval("Open", opening)
            model.opening = nil
        }
        if textChanged {
            textChanged = false
            list.measureAgain()
        }
        // Under a finger, nothing changes. What came in the meantime waits for the list to stop.
        guard !isHeld else {
            pace = Glide()
            _ = prepareNext()
            return
        }
        let seconds = link.targetTimestamp - link.timestamp
        if !folding.isEmpty { fold() }
        if rowsChanged { applyRows() }
        var isBusy = fitNextRow()
        // First the height of what is already there.
        if unfitted.isEmpty, let row = model.writing, let answer = row.answer, write(row, answer, seconds) { isBusy = true }
        if glide(seconds) { isBusy = true }
        if isEnding, !isBusy, !rowsChanged {
            isEnding = false
            if following == .answer { following = list.contentOffset.y > bottom + 1 ? .nothing : .newest }
        }
        if prepareNext() { isBusy = true }
        if !isBusy { link.isPaused = true }
    }

    /// Builds a row ahead of the scroll, if this frame has the time for it.
    private func prepareNext() -> Bool {
        CACurrentMediaTime() - link.timestamp > 0.004 || list.prepareNext()
    }

    private func answerEnded(_ row: MessageRow) {
        isEnding = true
        model.answerShown(row)
        feelEnd(row)
        // A cell follows its row one frame later. Until now the next frame made up for it: here is one more, or the last line of
        // a table could be missing from its height.
        unfitted += list.visible.map { list.ids[$0] }.filter { $0.message == row.id }
    }

    private func feelEnd(_ row: MessageRow) {
        guard ended != row.id else { return }
        ended = row.id
        if view.window != nil, UIApplication.shared.applicationState == .active, Preferences.hasHaptics { haptic.impactOccurred() }
    }

    /// Where the list goes by itself.
    private var target: CGFloat? {
        switch following {
        case .nothing: return nil
        case .newest: return bottom
        case .answer:
            // The beginning of the newest message.
            guard let first = list.ids.first else { return nil }
            let index = list.ids.prefix { $0.message == first.message }.count - 1
            return max(bottom, list.rect(at: index).maxY - list.bounds.height + list.contentInset.bottom)
        }
    }

    /// Takes the list closer to its target. False once it is there.
    private func glide(_ seconds: Double) -> Bool {
        let distance = target.map { $0 - list.contentOffset.y } ?? 0
        guard let target, abs(distance) > 0.3, !UIAccessibility.isReduceMotionEnabled else {
            if distance != 0 { list.contentOffset.y += distance }
            pace = Glide()
            return false
        }
        // Far away, crossing every message would be slow to draw and dizzying: start from one screen away.
        let screen = list.bounds.height
        if abs(distance) > 2 * screen { list.contentOffset.y = target - (distance > 0 ? screen : -screen) }
        list.contentOffset.y += pace.advance(target - list.contentOffset.y, seconds, scale: traitCollection.displayScale)
        return true
    }

    private func goToNewest() {
        list.setContentOffset(list.contentOffset, animated: false)  // stops a throw
        following = .newest
        resume()
    }

    private func showNewestButton() {
        let isShown = list.contentOffset.y - bottom > 160
        guard (newestButton.alpha == 1) != isShown else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.newestButton.alpha = isShown ? 1 : 0
            self.newestButton.transform = isShown ? .identity : CGAffineTransform(scaleX: 0.8, y: 0.8)
        }
    }
}

extension MessageListController: UIGestureRecognizerDelegate {
    /// Those of a selection take nothing from what they land on.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

extension MessageListController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        showNewestButton()
        guard !list.ids.isEmpty else { return }
        if list.visible.upperBound > list.ids.count - 120 { model.loadOlder() }
        for index in list.visible.upperBound..<min(list.visible.upperBound + 4, list.ids.count) {
            model.row(list.ids[index].message)?.prepare(list.ids[index].part)
        }
        resume()  // to build what comes
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        following = .nothing
        model.isListMoving = true
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { listStopped() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        listStopped()
    }

    private func listStopped() {
        model.isListMoving = false
        if list.contentOffset.y - bottom < 12 { following = .newest }
        resume()
    }
}

/// The messages fade under the title and under the field, where the mockup has a plain background.
private final class ShadeView: UIView {
    static let softness: CGFloat = 16

    var isAtTop = false
    var background = Palette.background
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
        let color = UIColor(background).resolvedColor(with: traitCollection)
        let colors = [color, color, color.withAlphaComponent(0)].map(\.cgColor)
        layer.colors = isAtTop ? colors : colors.reversed()
        let soft = min(Self.softness / max(bounds.height, 1), 1)
        layer.locations = (isAtTop ? [0, 1 - soft, 1] : [0, soft, 1]) as [NSNumber]
    }
}

/// A text that has one more line is drawn a frame before its row grows. In a row that is too small for it, iOS would center it,
/// and all its lines would jump by half of one.
private struct FromTheTop: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = fit(proposal.width, subviews)
        guard let height = proposal.height, height > 0, height.isFinite else { return size }  // the list asks for its height
        return CGSize(width: size.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }

    private func fit(_ width: CGFloat?, _ subviews: Subviews) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }
}
