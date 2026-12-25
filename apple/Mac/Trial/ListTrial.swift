#if DEBUG
import AppKit
import SubaCore
import SubaSamples
import SwiftUI

/// The message list on 2,000 messages, without a server. The numbers only mean something in an optimized build:
/// `SWIFT_OPTIMIZATION_LEVEL=-O`.
@MainActor
final class ListTrial {
    let server: FalseServer
    let window: NSWindow
    let controller: MessageListController
    var list: RowList { controller.list }
    private(set) var times: [Double] = []
    private var timer: Timer?

    init(messages: Int = 2_000) async throws {
        server = try await FalseServer(messages: FalseServer.long(messages))
        let router = Router(), start = CACurrentMediaTime()
        window = NSWindow(contentRect: CGRect(x: 60, y: 60, width: 900, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: NavigationStack { ChatScreen(destination: .init(id: FalseServer.conversation)) }.environment(server.client).environment(router))
        window.setContentSize(CGSize(width: 900, height: 760))
        window.orderBack(nil)
        window.layoutIfNeeded()
        func find(_ view: NSView?) -> RowList? { (view as? RowList) ?? view?.subviews.lazy.compactMap(find).first }
        guard let list = find(window.contentView), let controller = list.nextResponder as? MessageListController else { throw Trial.Failure(words: "no list") }
        self.controller = controller
        print("  opened in \(Self.ms(CACurrentMediaTime() - start))")
        settle()
    }

    static func ms(_ seconds: Double) -> String { String(format: "%.1f ms", seconds * 1_000) }

    // MARK: Frames

    /// Behind the other windows, the display link rests: this is a frame.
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

    // MARK: The scenario

    static func run(_ app: AppModel) async throws {
        let trial = try await ListTrial(), list = trial.list
        try Trial.check("does not open at its end: \(list.offset) and not \(list.bottom)", abs(list.offset - list.bottom) < 1)
        try trial.checkRows("at first")
        trial.shoot("list-open")
        trial.times = []

        // Never past what is loaded: an empty screen would be quick to draw.
        for (name, speed, count) in [("up", 40.0, 700), ("up, thrown", 120.0, 300), ("down", -60.0, 500)] {
            var isStuck = 0
            for frame in 0..<count {
                let end = max(list.documentView!.frame.height + list.contentInsets.top - list.height, list.bottom)
                trial.frame { trial.move(to: min(max(list.offset + speed, list.bottom), end)) }
                if list.offset == end || list.offset == list.bottom { isStuck += 1 }
                if frame.isMultiple(of: 4) { try await Task.sleep(for: .milliseconds(1)) }
            }
            trial.report(name)
            print("    at \(Int(list.offset)) of \(Int(list.documentView!.frame.height)), \(list.ids.count) rows, stuck for \(isStuck) frames, \(list.documentView!.subviews.count) cells")
            try Trial.check("nothing to scroll through", isStuck < count / 10)
        }
        let still = list.offset
        trial.scroll(30)
        trial.settle()
        try Trial.check("the wheel does nothing", list.offset > still + 5)
        try trial.checkRows("after a scroll")
        trial.shoot("list-scrolled")

        // The mouse over a paragraph makes it selectable, without a change of its height.
        guard let words = list.visible.first(where: { list.ids[$0].isText && list.rect(at: $0).minY > list.offset + 200 }) else {
            throw Trial.Failure(words: "no words on screen")
        }
        let middle = list.rect(at: words)
        list.hover(at: list.documentView!.convert(CGPoint(x: middle.midX, y: middle.midY), to: nil))
        try Trial.check("not selectable", list.cell(of: list.ids[words])?.selects == true)
        trial.settle()
        try trial.checkRows("under the mouse")

        // Reading above, while an answer is written.
        var isDone = false
        let read = trial.read, before = trial.top(of: read)!
        Task { await trial.server.write(.words); isDone = true }
        try await trial.run { isDone } each: {
            guard let now = trial.top(of: read), abs(now - before) < 0.6 else {
                throw Trial.Failure(words: "what is read moved: \(read.part) from \(before) to \(trial.top(of: read) ?? -1)")
            }
        }
        trial.report("writing out of sight")

        // The window gets another size.
        for width in [620.0, 1_300, 900] {
            let read = trial.read, before = trial.top(of: read)!
            let start = CACurrentMediaTime()
            trial.window.setContentSize(CGSize(width: width, height: 760))
            trial.frame()
            let took = CACurrentMediaTime() - start
            trial.settle()
            let now = trial.top(of: read) ?? -1
            print("  \(Int(width)) points wide in \(ms(took))")
            try Trial.check("resized to \(width), what is read moved from \(before) to \(now)", abs(now - before) < 1)
            try trial.checkRows("\(width) wide")
        }
        trial.times = []

        // At the end again, then an answer that is written on the screen.
        trial.controller.goToNewest()
        for _ in 0..<600 { trial.frame() }
        try Trial.check("not at the end: \(list.offset)", abs(list.offset - list.bottom) < 1)
        trial.times = []
        isDone = false
        Task { await trial.server.write(.long); isDone = true }
        var shots = 0
        try await trial.run { isDone } each: {
            for index in list.visible where list.rect(at: index).height > 0 && list.cell(of: list.ids[index]) == nil {
                throw Trial.Failure(words: "a hole while writing: \(list.ids[index].part)")
            }
            if trial.times.count.isMultiple(of: 150), shots < 3 { shots += 1; trial.shoot("list-writing-\(shots)") }
        }
        trial.report("writing on the screen")
        try trial.checkRows("written")
        trial.shoot("list-written")
        let last = list.ids.prefix { $0.message == list.ids[0].message }.count - 1
        let top = trial.top(of: list.ids[last])!
        try Trial.check("the long answer does not begin at the top: \(top)", abs(top - list.contentInsets.top) < 2)
    }
}
#endif
