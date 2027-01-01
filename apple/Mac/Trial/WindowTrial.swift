#if DEBUG
import AppKit
import SubaCore
import SwiftUI

/// The sidebar, the tasks and the files.
@MainActor
enum WindowTrial {
    static let scenarios: [String: Trial.Scenario] = ["window": look, "tasks": tasks, "files": files, "handling": handling, "everywhere": everywhere, "schedule": schedule, "engine": engine, "sidebar": sidebar, "selection": selection, "life": life, "removed": removed, "arrows": arrows, "export": export, "presence": presence]

    static var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true } }

    /// The window as AppKit draws it, then what scrolls in it, that it leaves empty. No glass.
    static func shoot(_ name: String, _ window: NSWindow? = window) {
        guard let view = window?.contentView?.superview, let image = Trial.picture(of: view) else { return print("no picture: \(name)") }
        let size = view.bounds.size, scale = CGFloat(image.width) / size.width
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        func draw(_ part: NSView, clippedTo scroll: NSScrollView) {
            guard let image = Trial.picture(of: part) else { return }
            context.saveGState()
            context.clip(to: scroll.convert(scroll.bounds, to: nil))
            context.draw(image, in: part.convert(part.bounds, to: nil))
            context.restoreGState()
        }
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                if let table = document as? NSTableView {
                    table.enumerateAvailableRowViews { row, _ in draw(row, clippedTo: scroll) }
                } else {
                    for part in document.subviews.isEmpty ? [document] : document.subviews { draw(part, clippedTo: scroll) }
                }
            } else {
                view.subviews.forEach(visit)
            }
        }
        visit(view)
        Trial.save(context.makeImage(), name)
    }

    private static func ask(_ element: NSObject, _ name: String) -> Any? {
        let new = NSSelectorFromString("accessibility\(name)"), old = NSSelectorFromString("accessibilityAttributeValue:")
        if element.responds(to: new), let value = element.perform(new)?.takeUnretainedValue() { return value }
        return element.responds(to: old) ? element.perform(old, with: "AX\(name)")?.takeUnretainedValue() : nil
    }

    private static func words(_ element: NSObject) -> [String] {
        ["Role", "Label", "Title", "Value", "Help"].compactMap { name in
            ask(element, name).map { ($0 as? NSAttributedString)?.string ?? "\($0)" }
        }.filter { !$0.isEmpty }
    }

    /// The first element that says this.
    static func element(_ name: String, in window: NSWindow? = window) throws -> NSObject {
        _ = tree(window)
        func find(_ element: NSObject, _ depth: Int) -> NSObject? {
            if words(element).dropFirst().contains(where: { $0 == name || $0.hasPrefix("\(name),") }) { return element }
            guard depth < 40 else { return nil }
            return (ask(element, "Children") as? [NSObject] ?? []).lazy.compactMap { find($0, depth + 1) }.first
        }
        guard let element = window.flatMap({ window in (ask(window, "Children") as? [NSObject] ?? []).lazy.compactMap { find($0, 0) }.first }) else { throw Trial.Failure(words: "no \(name)") }
        return element
    }

    /// Does to it what VoiceOver does.
    static func touch(_ name: String, in window: NSWindow? = window) throws {
        let element = try element(name, in: window), press = NSSelectorFromString("accessibilityPerformPress"), old = NSSelectorFromString("accessibilityPerformAction:")
        if element.responds(to: press) { element.perform(press) } else { element.perform(old, with: "AXPress") }
    }

    /// The window alone gets it: the mouse of the user does not move.
    static func click(_ name: String, count: Int = 1, _ kind: NSEvent.EventType = .leftMouseDown) async throws {
        guard let window, let frame = (try element(name).value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { throw Trial.Failure(words: "no frame of \(name)") }
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for number in 1...count {
            for kind in [kind, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: number, pressure: 1) else { continue }
                window.sendEvent(event)
                try await pause(0.03)
            }
        }
        try await pause()
    }

    /// What VoiceOver would say of a window.
    static func tree(_ window: NSWindow? = window) -> [String] {
        // Nothing else makes SwiftUI build it.
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        var lines: [String] = []
        func visit(_ element: NSObject, _ depth: Int) {
            lines.append(String(repeating: " ", count: depth) + words(element).joined(separator: " | "))
            for child in ask(element, "Children") as? [NSObject] ?? [] where depth < 40 { visit(child, depth + 1) }
        }
        if let window { visit(window, 0) }
        return lines
    }

    /// The app and its window believe that the user is there, who goes on with something else.
    static func pretendToBeActive() async throws {
        let window: @convention(block) (NSObject) -> NSWindow? = { _ in MainActor.assumeIsolated { WindowTrial.window } }
        let yes: @convention(block) (NSObject) -> Bool = { _ in true }
        for name in ["keyWindow", "mainWindow"] {
            class_replaceMethod(type(of: NSApp), NSSelectorFromString(name), imp_implementationWithBlock(window), "@@:")
        }
        class_replaceMethod(type(of: NSApp), NSSelectorFromString("isActive"), imp_implementationWithBlock(yes), "B@:")
        if let kind = Self.window.map({ type(of: $0) }) {
            for name in ["isKeyWindow", "isMainWindow"] { class_replaceMethod(kind, NSSelectorFromString(name), imp_implementationWithBlock(yes), "B@:") }
        }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        Self.window?.becomeKey()
        Self.window?.becomeMain()
        try await pause()
    }

    /// SwiftUI leaves the menus as they are while the app is not the active one.
    static func updateMenus() { for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) } }

    /// The keys by their place, as a keyboard sends them: what they write is up to its layout. Only this app gets it.
    enum Key: CGKeyCode { case f = 3, one = 18, two = 19, three = 20, four = 21, semicolon = 43, n = 45, space = 49, delete = 51 }

    static func event(_ key: Key, _ flags: CGEventFlags) -> NSEvent? {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key.rawValue, keyDown: true)
        event?.flags = flags
        return event.flatMap(NSEvent.init(cgEvent:))
    }

    @discardableResult
    static func press(_ key: Key, _ flags: CGEventFlags = .maskCommand) -> Bool {
        updateMenus()
        return event(key, flags).map { NSApp.mainMenu?.performKeyEquivalent(with: $0) == true } ?? false
    }

    // MARK: Something to show

    /// The same start each time: the server keeps what the last run left.
    static func fresh(_ app: AppModel) async throws -> Client {
        let client = try await Trial.pair(app)
        window?.setContentSize(CGSize(width: 1080, height: 760))
        (app.router.discussions, app.router.tasks, app.router.tab) = ([], [], .discussions)
        for task in client.tasks where !task.builtin { try await client.api.deleteTask(task.id) }
        let rows = try client.store.conversations(.all) + client.store.conversations(.archived)
        let ids = Set(rows.flatMap { [$0.id] + $0.others })
        if !ids.isEmpty { try await client.delete(Array(ids)) }
        for agent in client.agents.dropFirst() { try await client.api.deleteAgent(agent.id) }
        for (name, about, symbol, color) in [("Coach", "Sport et santé", "figure.run", "#0f766e"), ("Lecteur", "Résume ce que tu lui donnes", "book", "#b45309")] {
            var agent = AgentChanges()
            (agent.name, agent.description, agent.avatar) = (name, about, .init(symbol: symbol, color: color))
            _ = try await client.api.addAgent(agent)
        }
        try await Trial.eventually("not clean") { try client.agents.count == 3 && client.store.conversations(.all).isEmpty && !client.tasks.contains { !$0.builtin } }
        return client
    }

    @discardableResult
    static func talk(_ client: Client, _ text: String, _ title: String? = nil, agent: Int = 0, waits: Bool = true) async throws -> String {
        var message = OutgoingMessage(text: text)
        message.agent = client.agents[agent].id
        let id = newID()
        try client.send(message, to: id)
        if waits {
            try await Trial.eventually("no answer to \(text)") {
                let messages = try client.store.messages(client.store.thread(id).messages.map(\.id))
                return messages.contains { $0.role == .agent && !$0.isUnderWay }
            }
        }
        if let title { client.change([id], ConversationChanges(title: title)) }
        return id
    }

    static func pause(_ seconds: Double = 0.6) async throws { try await Task.sleep(for: .seconds(seconds)) }

    static func inBothThemes(_ name: String, _ window: @autoclosure () -> NSWindow? = window) async throws {
        for (theme, end) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            NSApp.appearance = NSAppearance(named: theme)
            try await pause()
            shoot("\(name)-\(end)", window())
        }
    }

    static let server = URL(filePath: ProcessInfo.processInfo.environment["SUBA_TRIAL_FOLDER"] ?? "/", directoryHint: .isDirectory)

    static func resize(_ width: CGFloat, _ height: CGFloat = 760) { window?.setContentSize(CGSize(width: width, height: height)) }

    // MARK: The sidebar

    /// A click gives the keyboard to the sidebar, then the conversation that opens takes it: in the same frame, or its line flashes in blue.
    private static func selection(_ app: AppModel) async throws {
        let client = try await fresh(app)
        for name in ["Première", "Deuxième", "Troisième"] { try await talk(client, "SAY bonjour", name) }
        app.router.discussions = [.init(id: try client.store.conversations(.all)[0].id)]
        try await pause(1)
        guard let outline, let window, let present = outline.selectedRowIndexes.first else { throw Trial.Failure(words: "nothing is selected") }
        for (index, name) in [(present + 1, "the second"), (present + 2, "the third"), (present, "the first")] {
            var flashes = 0, passes = 0
            // Each time that the main thread goes on to something else: what is there then may be drawn.
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 3_000_000) { _, _ in
                MainActor.assumeIsolated {
                    passes += 1
                    if outline.selectedRow == index, window.firstResponder === outline { flashes += 1 }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            // What a click does. A window that is behind the others would ignore a real one.
            window.makeFirstResponder(outline)
            outline.selectRowIndexes([index], byExtendingSelection: false)
            try await pause(1)
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            print("  \(name): \(passes) passes, \(flashes) with the keyboard still in the sidebar")
            try Trial.check("not selected", outline.selectedRow == index)
            try Trial.check("the field has no cursor", window.firstResponder is NSTextView)
            try Trial.check("the line flashes", flashes == 0)
        }
    }

    static var outline: NSOutlineView? {
        func find(_ view: NSView) -> NSOutlineView? { (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(find).first }
        return window?.contentView.flatMap(find)
    }

    /// The line that says this, as VoiceOver reads it.
    static func line(_ name: String) throws -> Int {
        guard let outline else { throw Trial.Failure(words: "no sidebar") }
        let rows = (ask(outline, "Children") as? [NSObject] ?? []).filter { ask($0, "Role") as? String == "AXRow" }
        func says(_ element: NSObject) -> Bool {
            words(element).dropFirst().contains { $0.hasPrefix(name) } || (ask(element, "Children") as? [NSObject] ?? []).contains(where: says)
        }
        guard let index = rows.firstIndex(where: says) else { throw Trial.Failure(words: "no line \(name)") }
        return index
    }

    static func select(_ names: String...) async throws {
        _ = tree()
        outline?.selectRowIndexes(IndexSet(try names.map(line)), byExtendingSelection: false)
        try await pause()
    }

    /// Of a right click on a line.
    static func menu(_ name: String) throws -> [String] {
        guard let outline, let window else { return [] }
        let rect = outline.rect(ofRow: try line(name)), point = outline.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return [] }
        guard let menu = outline.menu(for: event) else { return ["no menu"] }
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.map(\.title)
    }

    static func sidebar(_ app: AppModel) async throws {
        let client = try await fresh(app), router = app.router, state = WindowState.shared
        let first = try await talk(client, "SAY Lundi, dos et biceps.", "Programme", agent: 1)
        let second = try await talk(client, "SAY Voici ton relevé.", "Papiers")
        let third = try await talk(client, "SAY Trois idées à retenir.", "Article", agent: 2)
        client.change([first], ConversationChanges(pinned: true))
        try await pause(1)
        _ = tree()
        try Trial.check("the pinned one is not the first", try line("Programme") < line("Article") && line("Article") < line("Papiers"))

        try await select("Papiers")
        try Trial.check("not open: \(router.discussions)", router.discussions.map(\.id) == [second])
        try await select("Fichiers")
        try Trial.check("not the files", router.tab == .files)
        try await select("Papiers")
        try Trial.check("not back: \(router.tab)", router.tab == .discussions && router.discussions.map(\.id) == [second])
        router.open(conversation: third)
        try await pause()
        try Trial.check("the line does not follow", outline?.selectedRow == (try line("Article")))

        print("  one:", try menu("Papiers"))
        try await select("Article", "Papiers")
        try Trial.check("two lines, and another conversation: \(router.discussions)", router.discussions.map(\.id) == [third])
        print("  two:", try menu("Papiers"))
        print("  another one:", try menu("Programme"))
        shoot("sidebar-two")

        try await pretendToBeActive()
        window?.makeFirstResponder(outline)
        try await pause()
        guard let delete = event(.delete, []) else { return }
        window?.sendEvent(delete)
        try await pause()
        try Trial.check("asks for \(state.deleted.map(\.title))", state.deleted.count == 2)
        let alert = window?.attachedSheet
        try Trial.check("no alert", alert != nil)
        print("  alert:", tree(alert).joined(separator: "\n         "))
        try touch("Supprimer", in: alert)
        try await Trial.eventually("not deleted") { try client.store.conversations(.all).map(\.id) == [first] }
        try await pause()
        try Trial.check("still open: \(router.discussions)", router.discussions.isEmpty)
        shoot("sidebar-nothing")

        // The menus.
        try Trial.check("⇧⌘F", press(.f, [.maskCommand, .maskShift]))
        try await pause()
        try Trial.check("the cursor is not in the search: \(window?.firstResponder as Any)", window?.firstResponder is NSText)
        state.query = "biceps"
        try await pause(1)
        print("  found:", tree().filter { $0.contains("Programme") })
        shoot("sidebar-search")
        try await select("Programme")
        try Trial.check("not the message: \(router.discussions)", router.discussions.first?.id == first && router.discussions.first?.message != nil)
        state.query = "introuvable"
        try await pause(1.5)
        try Trial.check("does not say that there is nothing", tree().contains { $0.contains("Aucune discussion ne contient") })
        state.query = ""
        try await pause()
        try Trial.check("its line is not selected", outline?.selectedRow == (try line("Programme")))
        for (key, tab) in [(Key.two, Router.Tab.tasks), (.three, .tasks), (.four, .files), (.one, .discussions)] {
            try Trial.check("⌘\(key)", press(key))
            try await pause(0.2)
            try Trial.check("⌘\(key) leads to \(router.tab)", router.tab == tab)
        }
        // For the conversation that is open.
        let hold = "stop-\(newID().prefix(6))", work = try await talk(client, "HOLD \(hold)", "Longue tâche", waits: false)
        try await Trial.eventually("not at work") { try client.store.conversations(.all).contains { $0.id == work && $0.isAtWork } }
        try await pause()
        try await select("Longue tâche")
        try await pause(1)
        updateMenus()
        print("  menu:", NSApp.mainMenu!.items[4].submenu!.items.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" })
        try Trial.check("⌘.", press(.semicolon))
        try await Trial.eventually("not stopped") { try client.store.conversations(.all).contains { $0.id == work && !$0.isAtWork } }
        try Trial.check("⌘F", press(.f))
        try await pause(1)
        try Trial.check("no search in the conversation", tree().contains { $0.contains("Rechercher dans la discussion") })
        shoot("chat-search")
        func list(_ view: NSView?) -> RowList? { (view as? RowList) ?? view?.subviews.lazy.compactMap(list).first }
        (list(window?.contentView)?.nextResponder as? MessageListController)?.model.isSearching = false  // it has a list too
        try await pause(1)
        client.change([first], ConversationChanges(archived: true))
        state.filter = .archived
        try await pause(1)
        try Trial.check("not archived", tree().contains { $0.contains("Programme") })
        print("  archived:", try menu("Programme"))
        shoot("sidebar-archived")
        state.filter = .all
    }

    // MARK: The life of the window

    /// What macOS sends to the app, sent by itself.
    static func tell(_ kind: String, _ id: String, _ text: String? = nil) throws {
        func code(_ word: String) -> OSType { word.utf8.reduce(0) { $0 << 8 | OSType($1) } }
        let event = NSAppleEventDescriptor(eventClass: code(kind), eventID: code(id), targetDescriptor: .currentProcess(), returnID: -1, transactionID: 0)
        if let text { event.setParam(NSAppleEventDescriptor(string: text), forKeyword: code("----")) }
        try event.sendEvent(options: .noReply, timeout: 1)
    }

    /// The arrows go from one conversation to the next, and a click leads to the field.
    static func arrows(_ app: AppModel) async throws {
        let client = try await fresh(app)
        for name in ["A", "B", "C"] { try await talk(client, "SAY \(name)", name) }
        try await pretendToBeActive()
        try await select("C")
        try await pause(1)
        updateMenus()
        let names = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).map(\.title) ?? []
        try Trial.check("no way to hand over", names.contains("Confier à un autre agent"))
        guard let window, let outline else { throw Trial.Failure(words: "no list") }
        window.makeFirstResponder(outline)
        var seen: [String] = []
        for _ in 0..<2 {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                // Through the queue of the app, as from the keyboard: the field looks at the event that opened its conversation.
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false,
                    keyCode: 125).map { NSApp.postEvent($0, atStart: false) }
            }
            try await pause(1)
            try Trial.check("the sidebar lost the arrows to \(window.firstResponder.map { "\(type(of: $0))" } ?? "nobody")", window.firstResponder === outline)
            seen.append(app.router.discussions.first.flatMap { try? client.store.conversation($0.id)?.name } ?? "-")
        }
        try Trial.check("the arrows lead to \(seen)", seen == ["B", "A"])
    }

    /// Over a file that is there already: the former one only goes for the new one.
    static func export(_ app: AppModel) async throws {
        let new = Trial.home.appending(path: "nouveau.txt"), target = Trial.home.appending(path: "devis.txt")
        try Data("nouveau".utf8).write(to: new)
        try Data("ancien".utf8).write(to: target)
        try? Export.copy(Trial.home.appending(path: "absent.txt"), over: target)
        try Trial.check("lost for a file that is not there", try String(contentsOf: target, encoding: .utf8) == "ancien")
        try Export.copy(new, over: target)
        try Trial.check("not replaced", try String(contentsOf: target, encoding: .utf8) == "nouveau")
        let other = Trial.home.appending(path: "autre.txt")
        try Export.copy(new, over: other)
        try Trial.check("not copied", FileManager.default.fileExists(atPath: other.path(percentEncoded: false)) && FileManager.default.fileExists(atPath: new.path(percentEncoded: false)))
    }

    /// Its window closed, a Mac that was removed forgets everything all the same.
    static func removed(_ app: AppModel) async throws {
        let client = try await fresh(app)
        _ = try await talk(client, "SAY secret gardé.", "Une discussion")
        window?.performClose(nil)
        try await pause(1)
        _ = try? await client.api.removeDevice(client.api.pairing.device)
        try await Trial.eventually("still paired") { app.client == nil }
        try await Trial.eventually("its key is still there") { !FileManager.default.fileExists(atPath: Trial.home.appending(path: "credentials").path) }
        try await Trial.eventually("its database is still there") { !FileManager.default.fileExists(atPath: AppModel.folder.appending(path: "suba.db").path) }
    }

    /// What the server is told to be on the screen, and what is read: not the same once the user works in another app, or is gone.
    static func presence(_ app: AppModel) async throws {
        let client = try await fresh(app), id = try await talk(client, "SAY Un.", "Une discussion")
        defer { Presence.shared.untouched = { 0 } }
        func unread() throws -> Int { try client.store.conversation(id)?.unread ?? -1 }
        func hear(_ text: String) async throws {
            let count = try client.store.thread(id).messages.count
            try client.send(OutgoingMessage(text: "SAY \(text)"), to: id)
            try await Trial.eventually("no answer to \(text)") {
                let messages = try client.store.messages(client.store.thread(id).messages.map(\.id))
                return messages.count == count + 2 && !messages.contains(where: \.isUnderWay)
            }
            try await pause(1)
        }
        // Before `pretendToBeActive`: the window is behind those of the user.
        app.router.open(conversation: id)
        try await pause(1)
        print("  next to another app, in sight:", Presence.shared.isInSight)
        try Trial.check("read next to another app", try unread() > 0)
        try Trial.check("shown: \(client.shown ?? "nothing")", (client.shown == id) == Presence.shared.isInSight)
        try await pretendToBeActive()
        try await Trial.eventually("not read in front") { try client.shown == id && unread() == 0 }

        Presence.shared.untouched = { 121 }
        try await Trial.eventually("still there without anybody") { client.shown == nil }
        try await hear("Deux.")
        try Trial.check("read without anybody", try unread() > 0)
        Presence.shared.untouched = { 0 }
        try await Trial.eventually("not read by who is back") { try client.shown == id && unread() == 0 }
    }

    static func life(_ app: AppModel) async throws {
        let client = try await fresh(app)
        let first = try await talk(client, "SAY Bonjour.", "Une discussion")
        try await Trial.eventually("the Dock says \(NSApp.dockTile.badgeLabel ?? "nothing")") { NSApp.dockTile.badgeLabel == "1" }
        app.router.open(conversation: first)
        window?.setFrame(CGRect(x: 120, y: 130, width: 900, height: 640), display: true)
        try await pause()
        func find(_ view: NSView) -> NSView? { view is RowList ? view : view.subviews.lazy.compactMap { find($0) }.first }
        weak let list = window?.contentView.flatMap(find)
        try Trial.check("no messages", list != nil)

        window?.performClose(nil)
        try await pause(1)
        try Trial.check("still there", window?.isVisible != true)
        print("  the list of the messages is", list == nil ? "gone" : "still there")
        try await talk(client, "SAY Fenêtre fermée.")
        try Trial.check("not connected", client.isConnected)
        try await Trial.eventually("the Dock says \(NSApp.dockTile.badgeLabel ?? "nothing")") { NSApp.dockTile.badgeLabel == "2" }
        try tell("aevt", "rapp")
        try await Trial.eventually("a click on the icon does not open it", 5) { window?.isVisible == true }
        print("  back at", window!.frame, app.router.discussions.map(\.id) == [first])
        try Trial.check("it moved", window?.frame == CGRect(x: 120, y: 130, width: 900, height: 640))

        window?.performClose(nil)
        try await pause(1)
        try tell("GURL", "GURL", "suba://tasks")
        try await Trial.eventually("a link does not open it", 5) { window?.isVisible == true && app.router.tab == .tasks }
        try Trial.check("\(NSApp.windows.count { $0.isVisible }) windows", NSApp.windows.count { $0.isVisible } == 1)
        app.router.discussions = [.init(id: newID(), agent: client.agents[0].id, isIncognito: true)]
        try await pause(1)
        window?.performClose(nil)
        try await pause()
        try Trial.check("still private: \(app.router.discussions)", app.router.discussions.isEmpty)
        try tell("aevt", "rapp")
        try await Trial.eventually("not open for what follows", 5) { window?.isVisible == true }
    }

    // MARK: The tasks

    static func tasks(_ app: AppModel) async throws {
        let client = try await fresh(app), tomorrow = Date.now.addingTimeInterval(86_400).formatted(.iso8601), soon = Date.now.addingTimeInterval(8).formatted(.iso8601)
        for task in [
            #"{"action": "create", "name": "Résumé du matin", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#,
            #"{"action": "create", "name": "Sauvegardes", "schedule": "0 */6 * * *", "command": "echo raté >&2; exit 1"}"#,
            #"{"action": "create", "name": "Appeler Paul", "schedule": "\#(tomorrow)", "text": "Appelle Paul au sujet du devis"}"#,
            #"{"action": "create", "name": "Sortir les poubelles", "schedule": "\#(soon)", "text": "Les poubelles"}"#,
        ] { try await talk(client, "TOOL task \(task)") }
        app.router.tab = .tasks
        try await Trial.eventually("no tasks: \(client.tasks.map(\.name))") { client.tasks.count { !$0.builtin } == 4 }
        try await inBothThemes("tasks-upcoming")
        for task in client.tasks where !task.builtin { try await client.api.runTask(task.id) }
        try await Trial.eventually("nothing ran", 30) { client.tasks.filter { !$0.builtin }.allSatisfy { $0.last.result != nil && $0.last.result != .running } }
        try await pause(1)
        try await Trial.eventually("not over") { !client.tasks.over.isEmpty }
        try await pause()
        try touch("À traiter")
        try await pause(1)
        shoot("tasks-over")
        try await select("Récurrent")
        try Trial.check("not what repeats", app.router.place == .tasks(.recurring))
        try await inBothThemes("tasks-recurring")
        WindowState.shared.filter = .automatic
        try await pause()
        print("  menu of a task:", try menu("Résumé du matin"))
        try await select("Résumé du matin")
        try Trial.check("not its runs: \(app.router.discussions)", app.router.discussions.first?.isTask == true)
        shoot("sidebar-automatic")
        (WindowState.shared.filter, app.router.tab) = (.all, .tasks)
        try await pause()
        try touch("Résumé du matin")
        try await pause(1)
        try Trial.check("no runs: \(app.router.tasks)", app.router.tasks.last?.isTask == true)
        shoot("tasks-runs")
        resize(1600)
        try await pause(1)
        shoot("tasks-runs-1600")
        resize(1080)
        try touch("Aujourd’hui")
        try await pause(1)
        try Trial.check("no run: \(app.router.tasks)", app.router.tasks.count == 2)
        shoot("tasks-run")
        app.router.tasks = []
        try await pause()
        for width in [640.0, 1600] {
            resize(width)
            try await pause()
            shoot("tasks-\(Int(width))")
        }
        print(tree().joined(separator: "\n"))
    }

    // MARK: The files

    private static let names = ["Bilan du mois.html", "Carte.png", "Notes de réunion au titre plutôt long pour une tuile.txt", "Relevé.pdf"]

    /// An agent sends them.
    static func someFiles(_ app: AppModel) async throws -> Client {
        let client = try await fresh(app)
        let page = """
            <!doctype html><meta charset="utf-8"><style>body { font: 15px -apple-system; padding: 24px }</style><h1>Bilan du mois</h1>
            <p><a href="https://example.com/article">Le détail</a></p><script>suba.reply('Garde 30 copies')</script>
            """
        try Data(page.utf8).write(to: server.appending(path: names[0]))
        let image = NSImage(size: CGSize(width: 600, height: 400), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
        try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: server.appending(path: names[1]))
        try Data("Trois sauvegardes sur quatre.".utf8).write(to: server.appending(path: names[2]))
        let label = NSTextField(labelWithString: "Relevé de décembre")
        label.setFrameSize(CGSize(width: 300, height: 400))
        try label.dataWithPDF(inside: label.bounds).write(to: server.appending(path: names[3]))
        try await talk(client, "SAY Voici" + names.map { "\\nMEDIA:\(server.appending(path: $0).path(percentEncoded: false))" }.joined(), "Papiers du mois", agent: 1)
        app.router.tab = .files
        try await pause(3)
        return client
    }

    static func files(_ app: AppModel) async throws {
        _ = try await someFiles(app)
        try await inBothThemes("files-grid")
        for width in [640.0, 1600] {
            resize(width)
            try await pause()
            shoot("files-\(Int(width))")
        }
        resize(1080)
        UserDefaults.standard.set("list", forKey: Preferences.filesLayout)
        try await inBothThemes("files-list")
        resize(640)
        try await pause()
        shoot("files-list-640")
        print(tree().joined(separator: "\n"))
        UserDefaults.standard.removeObject(forKey: Preferences.filesLayout)
    }

    /// A window that is not the main one: a sheet, the preview of macOS.
    static func other(_ kind: String) -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.className.contains(kind) } }

    static func handling(_ app: AppModel) async throws {
        let client = try await someFiles(app)
        try await pretendToBeActive()
        let carte = try await client.api.files("Carte")[0]
        try await click("Carte.png")
        print("  selected:", try words(element("Carte.png")), try element("Carte.png").value(forKey: "accessibilitySelected") ?? "")
        shoot("files-selected")
        window?.sendEvent(event(.space, [])!)
        try await Trial.eventually("no preview", 5) { other("QLPreviewPanel") != nil }
        other("QLPreviewPanel")?.close()
        try await pause()

        // Out of the app.
        let folder = Trial.home.appending(path: "Enregistrés", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try await client.files.whole(carte)
        for _ in 0..<2 { try FileManager.default.copyItem(at: url, to: Export.free(url.lastPathComponent, in: folder)) }
        try Export.copy(url, over: folder.appending(path: "Carte.png"))
        try Trial.check("saved", try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted() == ["Carte 2.png", "Carte.png"])
        let provider = carte.provider(in: client.files)
        let size = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int, any Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: "public.png") { url, error in
                if let url, let data = try? Data(contentsOf: url) { done.resume(returning: data.count) } else { done.resume(throwing: error ?? CocoaError(.fileNoSuchFile)) }
            }
        }
        try Trial.check("dragged: \(size) and not \(carte.size), \(provider.suggestedName ?? "")", size == carte.size && provider.suggestedName == "Carte.png")

        // A folder.
        try await client.api.put([carte.id], in: "Vacances")
        WindowState.shared.refreshes += 1
        try await Trial.eventually("no folder") { tree().contains { $0.contains("Vacances") } }
        try await pause()
        shoot("files-folder")
        try await click("Vacances", count: 2)
        try Trial.check("not in the folder", window?.title == "Vacances" && tree().contains { $0.contains("Carte.png") })
        shoot("files-in-folder")
        app.router.tab = .tasks
        try await pause()
        app.router.tab = .files
        try await pause()
        try await client.api.put([carte.id], in: nil)

        // A page, whose words go to the field of its conversation.
        app.router.tab = .discussions
        try await pause()
        app.router.tab = .files
        try await pause(1.5)
        try await click("Bilan du mois", count: 2)
        try await Trial.eventually("no page") { window?.attachedSheet != nil }
        try await pause(2)
        guard let sheet = window?.attachedSheet else { return }
        print("  page:", sheet.frame, tree(sheet).joined(separator: "\n        "))
        shoot("page", sheet)
        try touch("Mettre cette réponse dans la discussion", in: sheet)
        try await pause(1.5)
        try Trial.check("the page is still there", window?.attachedSheet == nil)
        try Trial.check("not in its conversation: \(app.router.tab)", app.router.shown != nil)
        print("  draft:", try client.store.draft(app.router.shown!), app.router.proposed as Any)
        shoot("page-proposed")
        app.router.tab = .files
        try await pause(1.5)
        try await click("Bilan du mois", count: 2)
        try await Trial.eventually("no page") { window?.attachedSheet != nil }
        try await pause()
        try touch("Demander une modification", in: window?.attachedSheet)
        try await pause(1.5)
        let new = app.router.discussions.last
        try Trial.check("no new conversation", new?.agent == client.agents[1].id)
        try Trial.check("the page is not attached", !(client.attachmentDrafts(new!.id).waiting().isEmpty))
    }

    /// From any place to any other one, as fast as the user could.
    static func everywhere(_ app: AppModel) async throws {
        let client = try await someFiles(app), router = app.router
        try await talk(client, #"TOOL task {"action": "create", "name": "Résumé du matin", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#, "La tâche")
        try await Trial.eventually("no task") { client.tasks.contains { !$0.builtin } }
        let task = client.tasks.first { !$0.builtin }!
        try await client.api.runTask(task.id)
        try await Trial.eventually("no run") { try !client.store.conversations(.runs(of: task.id)).isEmpty }
        let run = try client.store.conversations(.runs(of: task.id))[0].id, some = try client.store.conversations(.personal).map(\.id)
        let places: [(String, () -> Void)] = [
            ("files", { router.tab = .files }), ("tasks", { (router.tab, router.tasks) = (.tasks, []) }), ("runs", { (router.tab, router.tasks) = (.tasks, [.runs(of: task.id)]) }),
            ("run", { (router.tab, router.tasks) = (.tasks, [.runs(of: task.id), .init(id: run)]) }), ("a conversation", { router.go(to: .chat(.init(id: some[0]))) }),
            ("another", { router.go(to: .chat(.init(id: some[1]))) }), ("runs in the list", { router.go(to: .chat(.runs(of: task.id))) }),
            ("run in the list", { (router.discussions, router.tab) = ([.runs(of: task.id), .init(id: run)], .discussions) }), ("nothing", { (router.discussions, router.tab) = ([], .discussions) }),
            ("new", { router.newConversation(with: client.agents[0].id) }),
        ]
        for wait in [0.4, 0.05] {
            for (from, go) in places {
                for (to, come) in places where from != to {
                    if let only = ProcessInfo.processInfo.environment["ONLY"]?.split(separator: ","), !only.contains(Substring(from)) || !only.contains(Substring(to)) { continue }
                    print("    at \(from)")
                    go()
                    try await pause(wait)
                    print("    \(from) -> \(to)")
                    come()
                    try await pause(wait)
                }
                print("  from \(from), \(wait) s")
            }
        }
    }

    /// No agent can answer, and the export of the settings.
    static func engine(_ app: AppModel) async throws {
        let client = try await fresh(app), fakes = server.appending(path: "fakes")
        let modes = ["claude", "codex", "opencode", "agy"].map { fakes.appending(path: "\($0).mode") }
        for mode in modes { try Data("logged-out".utf8).write(to: mode) }
        defer { for mode in modes { try? Data("ok".utf8).write(to: mode) } }
        // The server remembers for a while that they were signed in.
        try await Trial.eventually("still signed in", 90) {
            await client.loadBackends(again: true)
            try await pause(1)
            return !client.backends.contains(where: \.isReady)
        }
        try await inBothThemes("engine")
        try Trial.check("does not say it", tree().contains { $0.contains("Aucun moteur n’est connecté") })
        var isAsked = false
        let shows = app.router.showsSettings
        app.router.showsSettings = { isAsked = true }
        defer { app.router.showsSettings = shows }
        try touch("Aucun moteur n’est connecté")
        try await pause()
        try Trial.check("does not lead to the engines", isAsked && app.router.settings == [.usage])
    }

    static func schedule(_ app: AppModel) async throws {
        let client = try await fresh(app)
        try await talk(client, #"TOOL task {"action": "create", "name": "Résumé du matin", "schedule": "0 8 * * 1-5", "prompt": "SAY Trois sujets"}"#)
        try await Trial.eventually("no task") { client.tasks.contains { !$0.builtin } }
        let task = client.tasks.first { !$0.builtin }!
        for (name, isDark) in [("schedule-light", false), ("schedule-dark", true)] {
            await Trial.shoot(ScheduleSheet(task: task).environment(client), name, CGSize(width: 480, height: 520), isDark: isDark)
        }
        // With the size that a sheet gives it.
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        Self.window?.makeFirstResponder(nil)
        let controller = NSHostingController(rootView: Color.clear.frame(width: 700, height: 600).sheet(isPresented: .constant(true)) { ScheduleSheet(task: task) }.environment(client))
        window.contentViewController = controller
        window.orderBack(nil)
        try await pause(2)
        print("  its sheet:", window.attachedSheet?.frame ?? .zero)
        shoot("schedule-sheet", window.attachedSheet)
    }

    static func look(_ app: AppModel) async throws {
        let client = try await fresh(app), hold = "window-\(newID().prefix(6))"
        let first = try await talk(client, "SAY Lundi, dos et biceps. Mercredi, jambes.", "Programme de la semaine", agent: 1)
        let locked = try await talk(client, "SAY Voici ton relevé.", "Papiers")
        try await talk(client, "SAY **Trois** idées à retenir, et `un` bout de code.", "Article sur le sommeil, avec un titre assez long pour être coupé", agent: 2)
        let work = try await talk(client, "HOLD \(hold)", "Sauvegardes", waits: false)
        defer { try? Data().write(to: server.appending(path: "fakes/\(hold).released")) }
        client.change([first], ConversationChanges(pinned: true))
        client.change([locked], ConversationChanges(locked: true))
        try await Trial.eventually("not at work") { try client.store.conversations(.all).contains { $0.id == work && $0.isAtWork } }
        app.router.go(to: .chat(.init(id: first)))
        try await pause(1)
        try await inBothThemes("window")
        print(tree().joined(separator: "\n"))

        // In the sidebar, AppKit draws neither the grays nor the selection: the lines alone, then on the color of a selected one.
        let rows = try client.store.conversations(.all)
        for (name, isDark) in [("rows-light", false), ("rows-dark", true)] {
            await Trial.shoot(VStack(spacing: 0) {
                ForEach(rows) { SidebarRow(row: $0).padding(.horizontal, 10) }
                ForEach(rows) { SidebarRow(row: $0).padding(.horizontal, 10).environment(\.backgroundProminence, .increased).background(Color.accentColor).environment(\.colorScheme, .dark) }
            }.background(isDark ? Color.black : .white).environment(client), name, CGSize(width: 290, height: 440), isDark: isDark)
        }
        try Trial.check("⌘N", press(.n) && WindowState.shared.isChoosing)
        try await pause()
        try Trial.check("does not ask for the agent", other("Popover") != nil)
        shoot("picker", other("Popover"))
        WindowState.shared.isChoosing = false
    }
}
#endif
