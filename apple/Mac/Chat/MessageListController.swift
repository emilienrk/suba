import AppKit
import SubaCore
import SubaUI
import SwiftUI

/// The messages of a conversation. Three rules make it calm:
///
/// - What is being read never moves when rows grow or come: `RowList` makes up for it in the same frame.
/// - Each frame does one small thing: a row to measure, a piece of text, or a row to build ahead of the scroll.
/// - Only `glide` moves the list by itself, a little at each frame, towards the place that `following` asks for.
final class MessageListController: NSViewController {
    private enum Following {
        /// The answer being written, until its first line reaches the top of the window.
        case answer
        /// The very bottom, because the user went there.
        case newest
        /// Nothing: the user is reading.
        case nothing
    }

    let model: ChatModel
    let list = RowList()
    /// How far the list is from its newest message, for the button that leads there.
    private let place: ListPlace
    private var following = Following.newest
    private var pace = Glide()
    private var hasOpened = false
    private var rowsChanged = false
    /// The messages where something that was said becomes a step.
    private var folding: Set<String> = []
    /// Rows with another content, whose height has to be taken again, in this order.
    private var unfitted: [RowID] = []
    /// An answer is over, and its last heights are still to come: only then is it known where the list stays.
    private var isEnding = false
    /// The last message that the list knows of.
    private var newest: String?
    /// The trackpad moves the list, or its throw does.
    private var isHeld = false
    private var link: CADisplayLink?
    /// When the present frame began.
    private var beginning: CFTimeInterval = 0

    init(model: ChatModel, place: ListPlace) {
        (self.model, self.place) = (model, place)
        newest = model.rows.first?.id
        super.init(nibName: nil, bundle: nil)
        place.goToNewest = { [weak self] in self?.goToNewest() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Views

    override func loadView() { view = list }

    override func viewDidLoad() {
        super.viewDidLoad()
        list.kind = { [unowned self] in model.row($0.message)?.kind($0.part) ?? "" }
        list.fill = { [unowned self] id, cell in
            guard let row = model.row(id.message) else { return }
            cell.fill(content(id, row))
            if hasMenu(id) { cell.makeMenu = { [weak self, weak cell] in self?.menu(of: row, cell?.hasKeyboard == true) } }
        }
        // The rows that wait for the text of an answer. Those that have some get their height from `fitNextRow`.
        list.firstHeight = { [unowned self] id in
            guard id.isText, id.part != .text(0), let row = model.row(id.message), row.isWriting else { return nil }
            return 0
        }
        list.onUserScroll = { [unowned self] in following = list.offset - list.bottom < 12 ? .newest : .nothing }
        list.onScroll = { [unowned self] in scrolled() }
        list.onHover = { [unowned self] in hovered($0) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrollBegan), name: NSScrollView.willStartLiveScrollNotification, object: list)
        center.addObserver(self, selector: #selector(scrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: list)
        model.onChange = { [weak self] in self?.modelChanged($0) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if link == nil {
            link = view.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        resume()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !hasOpened, list.column > 0 else { return }  // rows are as tall as the width makes them: never before it is known
        hasOpened = true
        applyRows()
        resume()
    }

    /// The bars above and under the list, which its messages go behind.
    func setBars(top: CGFloat, bottom: CGFloat) {
        let insets = NSEdgeInsets(top: top + 8, left: 0, bottom: bottom + 8, right: 0), old = list.contentInsets
        guard insets.top != old.top || insets.bottom != old.bottom else { return }
        // What is above the field rises with it, wherever the user is reading.
        let offset = list.offset + old.bottom - insets.bottom
        list.contentInsets = insets
        list.offset = offset
        resume()
    }

    /// The link holds its target: without this, a closed conversation would never go away.
    func close() {
        link?.invalidate()
        model.close()
    }

    // MARK: Rows

    private func content(_ id: RowID, _ row: MessageRow, isSelectable: Bool = false) -> some View {
        let column = list.column
        let view = MessageRowView(row: row, part: id.part, width: column, model: model) { [weak self] in
            self?.open($0) ?? .discarded
        } onResize: { [weak self] in
            self?.resized(id, $0)
        }
        // These have a state of their own, which a reused cell would give to another message.
        return Group { if ["code", "table", "part"].contains(row.kind(id.part)) { view.id(id) } else { view } }
            .modifier(Selectable(isOn: isSelectable))
            .frame(width: column, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            // A text that has one more line is drawn a frame before its row grows: it stays at the top.
            .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Text that can be selected takes twice as long to draw, so only what the mouse went over can be, once the list is still. It
    /// stays so: a selection must be there when the mouse is not any more.
    private func hovered(_ id: RowID) {
        guard !isHeld, id.isText || id.part == .bubble || id.part == .work && Preferences.showsAsides, let cell = list.cell(of: id), !cell.selects, let row = model.row(id.message),
              !row.isWriting else { return }
        cell.fill(content(id, row, isSelectable: true))
        cell.selects = true
    }

    /// `isSelecting`: a passage of it may be selected.
    private func menu(of row: MessageRow, _ isSelecting: Bool) -> NSMenu {
        let menu = NSHostingMenu(rootView: MessageMenu(row: row, model: model))
        if isSelecting {
            menu.insertItem(NSMenuItem(title: String(localized: "Copier la sélection"), action: #selector(NSText.copy(_:)), keyEquivalent: ""), at: 0)
        }
        return menu
    }

    /// Not on a card, whose fields have a menu of their own, nor on a wave, which says nothing of the message.
    private func hasMenu(_ id: RowID) -> Bool {
        switch id.part {
        case .block, .wave: false
        default: true
        }
    }

    /// A card unfolded, or a field in it grew. What is under it moves, not what is above.
    private func resized(_ id: RowID, _ height: CGFloat) {
        guard let known = list.height(of: id), abs(known - height) > 0.5 else { return }
        guard !isHeld else {
            unfitted.append(id)
            return
        }
        // Unfolded by the user, it is what they look at. A height that settles by a point is not, nor a card that was answered.
        if id.part == .work, let row = model.row(id.message), row.isTouched { (row.isTouched, following) = (false, .nothing) }
        list.keepingPlace(growing: [id]) { list.setHeight(height, of: id) }
        resume()
    }

    private func open(_ link: URL) -> OpenURLAction.Result {
        if link == .pending { return .discarded }  // its address is still being written
        return .systemAction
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
            if let before, let now = beginning() { list.offset += now - before }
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
            hasMoved = answer.advance(seconds, animated: !isStill)
        } else if answer.isBehind, list.offset - list.bottom < room {
            hasMoved = answer.catchUp()
        } else {
            return false  // far below the window: it waits until the user comes closer
        }
        guard hasMoved else { return answer.isBehind }
        if list.index(of: row.writingID) == nil || !answer.isWriting { applyRows() }
        fitLater(answer.takeChanged().sorted().map { RowID(message: row.id, part: .text($0)) })
        if !answer.isWriting { answerEnded(row) }
        return true
    }

    private var isStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// How far below the window the text of an answer is made ready. All of it for VoiceOver, which reads ahead.
    private var room: CGFloat { NSWorkspace.shared.isVoiceOverEnabled ? .greatestFiniteMagnitude : 3 * list.height }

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
            if following == .newest, model.rows.first?.id != newest { following = .answer }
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
        newest = model.rows.first?.id
        resume()
    }

    /// The beginning of this message, near the top of the window.
    private func reveal(_ message: String) {
        applyRows()
        following = .nothing
        let shown = model.holder(of: message)
        for _ in 0..<3 {  // the rows on the way had a guessed height the first time
            guard let row = list.ids.lastIndex(where: { $0.message == shown }) else { return }
            list.offset = max(list.bottom, list.rect(at: row).maxY + list.contentInsets.top - list.height)
            list.layOutRows()
        }
        resume()
    }

    // MARK: Moving

    private var isWritingVisible: Bool {
        guard let index = model.writing.flatMap({ list.index(of: $0.writingID) }) else { return false }
        let rect = list.rect(at: index)
        return rect.minY < list.offset + list.height && rect.maxY >= list.offset
    }

    private func resume() {
        if link?.isPaused == true { link?.isPaused = false }
    }

    @objc private func tick() {
        guard let link else { return }
        if !step(link.targetTimestamp - link.timestamp, since: link.timestamp) { link.isPaused = true }
    }

    /// One frame. False when nothing is left to do.
    @discardableResult
    func step(_ seconds: Double, since beginning: CFTimeInterval) -> Bool {
        self.beginning = beginning
        if let opening = model.opening, !list.ids.isEmpty {  // the frame before this one was the first with messages
            ChatModel.signposter.endInterval("Open", opening)
            model.opening = nil
        }
        // Under the fingers, nothing changes. What came in the meantime waits for the list to stop.
        guard !isHeld else {
            pace = Glide()
            _ = prepareNext()
            return true
        }
        if !folding.isEmpty { fold() }
        if rowsChanged { applyRows() }
        var isBusy = fitNextRow()
        // First the height of what is already there.
        if unfitted.isEmpty, let row = model.writing, let answer = row.answer, write(row, answer, seconds) { isBusy = true }
        if glide(seconds) { isBusy = true }
        if isEnding, !isBusy, !rowsChanged {
            isEnding = false
            if following == .answer { following = list.offset > list.bottom + 1 ? .nothing : .newest }
        }
        if prepareNext() { isBusy = true }
        return isBusy
    }

    /// Builds a row ahead of the scroll, if this frame has the time for it.
    private func prepareNext() -> Bool {
        CACurrentMediaTime() - beginning > 0.004 || list.prepareNext()
    }

    private func answerEnded(_ row: MessageRow) {
        isEnding = true
        model.answerShown(row)
        // A cell follows its row one frame later: here is one more, or the last line of a table could be missing from its height.
        unfitted += list.visible.map { list.ids[$0] }.filter { $0.message == row.id }
    }

    /// Where the list goes by itself.
    private var target: CGFloat? {
        switch following {
        case .nothing: return nil
        case .newest: return list.bottom
        case .answer:
            // The beginning of the newest message.
            guard let first = list.ids.first else { return nil }
            let index = list.ids.prefix { $0.message == first.message }.count - 1
            return max(list.bottom, list.rect(at: index).maxY - list.height + list.contentInsets.top)
        }
    }

    /// Takes the list closer to its target. False once it is there.
    private func glide(_ seconds: Double) -> Bool {
        let distance = target.map { $0 - list.offset } ?? 0
        guard let target, abs(distance) > 0.3, !isStill else {
            list.offset += distance
            pace = Glide()
            return false
        }
        // Far away, crossing every message would be slow to draw and dizzying: start from one screen away.
        if abs(distance) > 2 * list.height { list.offset = target - (distance > 0 ? list.height : -list.height) }
        list.offset += pace.advance(target - list.offset, seconds, scale: Double(view.window?.backingScaleFactor ?? 2))
        return true
    }

    func goToNewest() {
        following = .newest
        resume()
    }

    @objc private func scrollBegan() { isHeld = true }

    @objc private func scrollEnded() {
        isHeld = false
        list.hover()
        resume()
    }

    private func scrolled() {
        place.isFar = list.offset - list.bottom > 160
        guard !list.ids.isEmpty else { return }
        let visible = list.visible
        if visible.upperBound > list.ids.count - 120 { model.loadOlder() }
        for index in visible.upperBound..<min(visible.upperBound + 4, list.ids.count) {
            model.row(list.ids[index].message)?.prepare(list.ids[index].part)
        }
        resume()  // to build what comes
    }
}

/// What the list says to the views around it, and what they ask of it.
@MainActor @Observable
final class ListPlace {
    fileprivate(set) var isFar = false
    @ObservationIgnored fileprivate(set) var goToNewest: () -> Void = {}
}

/// A passage of one paragraph. `SelectionSheet` has the whole message.
private struct Selectable: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn { content.textSelection(.enabled) } else { content }
    }
}
