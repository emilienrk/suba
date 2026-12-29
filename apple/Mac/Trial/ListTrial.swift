#if DEBUG
import AppKit
import SubaCore
import SubaSamples

/// The message list on 2,000 messages, without a server. The numbers only mean something in an optimized build:
/// `SWIFT_OPTIMIZATION_LEVEL=-O`.
@MainActor
enum ListTrial {
    static func run(_ app: AppModel) async throws {
        let server = try await FalseServer(messages: FalseServer.long())
        let trial = try ChatStage(server.client, .init(id: FalseServer.conversation)), list = trial.list
        print("  opened in \(ChatStage.ms(trial.opening))")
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
        Task { await server.write(.words); isDone = true }
        try await trial.run { isDone } each: {
            guard let now = trial.top(of: read), abs(now - before) < 0.6 else {
                throw Trial.Failure(words: "what is read moved: \(read.part) from \(before) to \(trial.top(of: read) ?? -1)")
            }
        }
        trial.report("writing out of sight")

        // The window gets another size.
        for (width, height) in [(620.0, 700.0), (1_300, 900), (900, 760)] {
            let read = trial.read, before = trial.top(of: read)!
            let start = CACurrentMediaTime()
            trial.window.setContentSize(CGSize(width: width, height: height))
            trial.frame()
            let took = CACurrentMediaTime() - start
            trial.settle()
            let now = trial.top(of: read) ?? -1
            print("  \(Int(width)) points wide in \(ChatStage.ms(took)), from \(before) to \(now), bars \(list.contentInsets.top) and \(list.contentInsets.bottom)")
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
        Task { await server.write(.long); isDone = true }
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

    /// The mouse goes over the messages: their text can then be selected, and must not move for it.
    static func hover(_ app: AppModel) async throws {
        /// The lines that something is drawn on, from the top.
        func ink(_ cell: RowCell) -> [Int] {
            guard let image = Trial.picture(of: cell) else { return [] }
            let map = NSBitmapImageRep(cgImage: image)
            return (0..<map.pixelsHigh).map { y in (0..<map.pixelsWide / 2).count { (map.colorAt(x: $0 * 2, y: y)?.alphaComponent ?? 0) > 0.3 } }
        }
        let server = try await FalseServer(messages: FalseServer.long(40)), stage = try ChatStage(server.client, .init(id: FalseServer.conversation)), list = stage.list
        var moved: [String] = [], seen = 0
        for _ in 0..<4 {
            for id in list.visible.map({ list.ids[$0] }) where id.isText || id.part == .bubble {
                guard let index = list.index(of: id), list.rect(at: index).height > 0, let cell = list.cell(of: id), !cell.selects else { continue }
                let before = ink(cell), height = list.rect(at: index).height, asked = cell.asked
                let rect = list.rect(at: index)
                list.hover(at: list.documentView!.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil))
                guard cell.selects else { continue }
                try await Task.sleep(for: .milliseconds(30))
                stage.settle()
                seen += 1
                let after = ink(cell), now = list.index(of: id).map { list.rect(at: $0).height } ?? -1
                let first = (before.firstIndex { $0 > 0 } ?? -1, after.firstIndex { $0 > 0 } ?? -1), last = (before.lastIndex { $0 > 0 } ?? -1, after.lastIndex { $0 > 0 } ?? -1)
                if abs(first.0 - first.1) > 1 || abs(last.0 - last.1) > 1 || abs(now - height) > 0.1 {
                    moved.append("\(id.part): \(height) to \(now) points, asked \(asked) then \(cell.asked), ink \(first.0)…\(last.0) to \(first.1)…\(last.1)")
                }
            }
            for _ in 0..<15 { stage.frame { stage.move(to: list.offset + 40) } }
            stage.settle()
        }
        print("  \(seen) texts under the mouse, \(moved.count) of them moved")
        for line in moved.prefix(12) { print("    \(line)") }
        try Trial.check("nothing was tried", seen > 5)
        try Trial.check("a text moves under the mouse", moved.isEmpty)
        stage.close()
    }

    /// A mouse with a wheel says neither when it begins nor when it ends, unlike the trackpad: the list must not go back between two notches.
    static func wheel(_ app: AppModel) async throws {
        let server = try await FalseServer(messages: FalseServer.long(40)), stage = try ChatStage(server.client, .init(id: FalseServer.conversation)), list = stage.list
        try Trial.check("not at the end", abs(list.offset - list.bottom) < 1)
        var last = list.offset, back: CGFloat = 0, furthest = last
        for count in 0..<160 {
            if count < 100, count.isMultiple(of: 40), let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 8, wheel2: 0, wheel3: 0).flatMap(NSEvent.init) {
                list.scrollWheel(with: event)
            }
            stage.frame()
            back += max(0, last - list.offset)
            last = list.offset
            furthest = max(furthest, last)
            try await Task.sleep(for: .milliseconds(8))
        }
        print("  \(Int(furthest - list.bottom)) points up at most, \(Int(back)) points back")
        try Trial.check("the wheel moves nothing", furthest - list.bottom > 5)
        try Trial.check("the list goes back by \(Int(back)) points", back < 1)
        stage.close()
    }

    /// What an agent says between its actions, first among its steps, then in the conversation: it does not move as it becomes a step.
    static func asides(_ app: AppModel) async throws {
        for (name, shows, isFar) in [("folded", false, false), ("shown", true, false), ("shown from above", true, true)] {
            UserDefaults.standard.set(shows, forKey: Preferences.asides)
            defer { UserDefaults.standard.removeObject(forKey: Preferences.asides) }
            let server = try await FalseServer(messages: FalseServer.long(40))
            let stage = try ChatStage(server.client, .init(id: FalseServer.conversation)), list = stage.list
            if isFar {
                for _ in 0..<30 { stage.frame { stage.move(to: stage.list.offset + 40) } }
                stage.settle()
            }
            stage.times = []
            let read = stage.read, still = stage.top(of: read)!
            var isDone = false, last: CGFloat?, worst: CGFloat = 0, shots = 0, parts = 0
            Task { await server.work(); isDone = true }
            try await stage.run { isDone } each: {
                try stage.checkHoles(name)
                if isFar {
                    guard let now = stage.top(of: read), abs(now - still) < 0.6 else { throw Trial.Failure(words: "\(name): what is read moved") }
                    return
                }
                guard let row = stage.controller.model.rows.first(where: { $0.message.role == .agent && $0.message.position > 40 }),
                      let index = list.ids.lastIndex(where: { $0.message == row.id }) else { return }
                let top = list.offset + list.height - list.rect(at: index).maxY
                if let last { worst = max(worst, abs(top - last)) }
                last = top
                if row.parts.count != parts {
                    parts = row.parts.count
                    shots += 1
                    if shows { stage.shoot("asides-\(shots)") }
                }
            }
            stage.settle()
            try stage.checkRows(name)
            stage.shoot("asides-\(name)")
            stage.report(name)
            print("    the beginning moves by \(Int(worst)) points at most in a frame")
            try Trial.check("\(name): it jumps", worst < 40)
            stage.close()
        }
    }

    /// Said twice without an action in between, then a setting that changes in the middle: each text is there once.
    static func asidesOnce(_ app: AppModel) async throws {
        defer { UserDefaults.standard.removeObject(forKey: Preferences.asides) }
        for (name, before, changes) in [("two texts", true, false), ("turned on at work", false, true)] {
            UserDefaults.standard.set(before, forKey: Preferences.asides)
            let server = try await FalseServer(messages: FalseServer.long(10))
            let stage = try ChatStage(server.client, .init(id: FalseServer.conversation)), model = stage.controller.model
            var isDone = false
            Task { await server.work(isActing: changes); isDone = true }
            func row() -> MessageRow? { model.rows.first { $0.message.role == .agent && $0.message.position > 10 } }
            func times(_ words: String) -> Int {
                guard let row = row() else { return 0 }
                let steps = row.hasAsides ? row.steps?.count { $0.detail.contains(words) || $0.label.contains(words) } ?? 0 : 0
                return steps + (row.answer?.blocks.contains { [$0.content].words.contains(words) } == true ? 1 : 0)
            }
            var hasChanged = !changes, worst = 0
            try await stage.run { isDone } each: {
                if !hasChanged, row()?.actionCount ?? 0 > 0 {
                    hasChanged = true
                    UserDefaults.standard.set(true, forKey: Preferences.asides)
                }
                if hasChanged, stage.times.count.isMultiple(of: 5) { worst = max(worst, times("de cette nuit")) }
            }
            stage.settle()
            try stage.checkRows(name)
            try Trial.check("\(name): there \(times("de cette nuit")) times, and \(worst) at worst", times("de cette nuit") == 1 && worst <= 1)
            stage.close()
        }
    }
}
#endif
