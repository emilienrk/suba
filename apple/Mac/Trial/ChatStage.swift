#if DEBUG
import AppKit
import SubaCore
import SwiftUI

/// A conversation in a window of its own, behind the others: there the display link rests, and the frames are ours.
@MainActor
final class ChatStage {
    let window: NSWindow
    private var last: MessageListController
    /// Of the conversation that is there now.
    var controller: MessageListController {
        if let list = Self.find(window.contentView), let found = list.nextResponder as? MessageListController { last = found }
        return last
    }

    private static func find(_ view: NSView?) -> RowList? { (view as? RowList) ?? view?.subviews.lazy.compactMap(find).first }

    var list: RowList { controller.list }
    let opening: Double
    var times: [Double] = []

    /// As in the app: the router says which one.
    private struct Shown: View {
        let router: Router

        var body: some View { NavigationStack { if let chat = router.discussions.last { chat.screen } } }
    }
    let router = Router()

    init(_ client: Client, _ chat: Router.Chat, width: CGFloat = 900, isDark: Bool = false) throws {
        let start = CACurrentMediaTime()
        router.discussions = [chat]
        window = NSWindow(contentRect: CGRect(x: 60, y: 60, width: width, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.contentViewController = NSHostingController(rootView: Shown(router: router).environment(client).environment(router))
        window.setContentSize(CGSize(width: width, height: 760))
        window.orderBack(nil)
        window.layoutIfNeeded()
        guard let list = Self.find(window.contentView), let found = list.nextResponder as? MessageListController else { throw Trial.Failure(words: "no list") }
        last = found
        opening = CACurrentMediaTime() - start
        settle()
    }

    static func ms(_ seconds: Double) -> String { String(format: "%.1f ms", seconds * 1_000) }

    // MARK: Frames

    @discardableResult
    func frame(_ change: () -> Void = {}) -> Bool {
        let start = CACurrentMediaTime()
        change()
        let isBusy = controller.step(1 / 120, since: start)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        times.append(CACurrentMediaTime() - start)
        return isBusy
    }

    func settle() { for _ in 0..<2_000 where !frame() { break } }

    /// Frames in real time, while something else happens.
    func run(_ isDone: @escaping () -> Bool, each: () throws -> Void = {}) async throws {
        while !isDone() {
            frame()
            try each()
            try await Task.sleep(for: .milliseconds(6))
        }
        settle()
    }

    func report(_ name: String) {
        let sorted = times.sorted(), count = sorted.count
        guard count > 0 else { return }
        print("  \(name): \(count) frames, mean \(Self.ms(sorted.reduce(0, +) / Double(count))), 99% \(Self.ms(sorted[count * 99 / 100])), "
              + "worst \(Self.ms(sorted[count - 1])), over 8.3 ms: \(sorted.count { $0 > 0.00833 }), over 16.7 ms: \(sorted.count { $0 > 0.0167 })")
        times = []
    }

    // MARK: What it shows

    /// What the user sees of the row, from the top of the window.
    func top(of id: RowID) -> CGFloat? { list.index(of: id).map { list.offset + list.height - list.rect(at: $0).maxY } }

    /// The first row that begins on screen.
    var read: RowID { list.ids[list.visible.last { list.rect(at: $0).maxY <= list.offset + list.height - list.contentInsets.top } ?? list.visible.lowerBound] }

    /// Every row on screen is there, as tall as it asks for.
    func checkRows(_ when: String) throws {
        for index in list.visible where list.rect(at: index).height > 0 {
            let id = list.ids[index]
            guard let cell = list.cell(of: id) else { throw Trial.Failure(words: "\(when): no cell for \(id.part)") }
            let height = list.rect(at: index).height
            if abs(cell.asked - height) > 1 { throw Trial.Failure(words: "\(when): \(id.part) is \(height) tall and asks for \(cell.asked)") }
        }
    }

    /// While something is written, a height may be late by a frame, but every row has its cell.
    func checkHoles(_ when: String) throws {
        for index in list.visible where list.rect(at: index).height > 0 && list.cell(of: list.ids[index]) == nil {
            throw Trial.Failure(words: "\(when): a hole in the place of \(list.ids[index].part)")
        }
    }

    func shoot(_ name: String) {
        let seen = CGRect(x: 0, y: list.offset, width: list.contentView.bounds.width, height: list.height)
        guard let context = CGContext(
            data: nil, width: Int(seen.width * 2), height: Int(seen.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(window.effectiveAppearance.name == .darkAqua ? CGColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 1) : .white)
        context.fill(CGRect(x: 0, y: 0, width: 1e5, height: 1e5))
        context.scaleBy(x: 2, y: 2)
        for index in list.visible {
            guard let cell = list.cell(of: list.ids[index]), let image = Trial.picture(of: cell) else { continue }
            context.draw(image, in: list.rect(at: index).offsetBy(dx: 0, dy: -seen.minY))
        }
        Trial.save(context.makeImage(), name)
    }

    /// As the user does it: not by `offset`, which is for the list itself.
    func move(to offset: CGFloat) {
        list.contentView.setBoundsOrigin(CGPoint(x: 0, y: offset))
        list.reflectScrolledClipView(list.contentView)
    }

    func scroll(_ points: CGFloat) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(points), wheel2: 0, wheel3: 0)
            .flatMap(NSEvent.init(cgEvent:)) else { return }
        list.scrollWheel(with: event)
    }

    // MARK: What the user does

    var field: MessageField.FieldView? {
        func find(_ view: NSView?) -> MessageField.FieldView? { (view as? MessageField.FieldView) ?? view?.subviews.lazy.compactMap(find).first }
        return find(window.contentView)
    }

    func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ).map(window.sendEvent)
        }
    }

    /// In the content of a row, from its top left corner.
    func click(_ id: RowID, _ point: CGPoint) {
        guard let cell = list.cell(of: id) else { return }
        let place = cell.convert(CGPoint(x: (cell.bounds.width - list.column) / 2 + point.x, y: point.y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ).map(window.sendEvent)
        }
    }

    func type(_ text: String) { field?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func pressReturn(_ flags: NSEvent.ModifierFlags = []) { press("\r", 36, flags) }

    /// Frames until something is true.
    func wait(_ what: @autoclosure () -> String, _ seconds: Double = 15, _ condition: () throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while try !condition() {
            guard ContinuousClock.now < end else { throw Trial.Failure(words: what()) }
            frame()
            try await Task.sleep(for: .milliseconds(8))
        }
        settle()
    }

    func close() { window.contentViewController = nil; window.close() }
}
#endif
