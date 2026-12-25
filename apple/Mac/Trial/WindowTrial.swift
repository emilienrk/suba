#if DEBUG
import AppKit
import SubaCore
import SwiftUI

/// The sidebar, the tasks and the files.
@MainActor
enum WindowTrial {
    static let scenarios: [String: Trial.Scenario] = ["explore": explore, "tasks": tasks, "files": files]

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

    /// Does what VoiceOver does to the first element that says this.
    static func touch(_ name: String, in window: NSWindow? = window) throws {
        _ = tree(window)
        func find(_ element: NSObject, _ depth: Int) -> NSObject? {
            if words(element).dropFirst().contains(where: { $0 == name || $0.hasPrefix("\(name),") }) { return element }
            guard depth < 40 else { return nil }
            return (ask(element, "Children") as? [NSObject] ?? []).lazy.compactMap { find($0, depth + 1) }.first
        }
        guard let element = window.flatMap({ window in (ask(window, "Children") as? [NSObject] ?? []).lazy.compactMap { find($0, 0) }.first }) else { throw Trial.Failure(words: "no \(name)") }
        let press = NSSelectorFromString("accessibilityPerformPress"), old = NSSelectorFromString("accessibilityPerformAction:")
        if element.responds(to: press) { element.perform(press) } else { element.perform(old, with: "AXPress") }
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

    @discardableResult
    static func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command, code: UInt16 = 0) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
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
        try touch("Récurrent")
        try await pause(1)
        try await inBothThemes("tasks-recurring")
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

    static func files(_ app: AppModel) async throws {
        let client = try await fresh(app)
        let names = ["Bilan du mois.html", "Carte.png", "Notes de réunion au titre plutôt long pour une tuile.txt", "Relevé.pdf"]
        try Data("<h1>Bilan du mois</h1><p><a href='https://example.com'>Le détail</a></p>".utf8).write(to: server.appending(path: names[0]))
        let image = NSImage(size: CGSize(width: 600, height: 400), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
        try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: server.appending(path: names[1]))
        try Data("Trois sauvegardes sur quatre.".utf8).write(to: server.appending(path: names[2]))
        let label = NSTextField(labelWithString: "Relevé de décembre")
        label.setFrameSize(CGSize(width: 300, height: 400))
        try label.dataWithPDF(inside: label.bounds).write(to: server.appending(path: names[3]))
        try await talk(client, "SAY Voici" + names.map { "\\nMEDIA:\(server.appending(path: $0).path(percentEncoded: false))" }.joined(), "Papiers du mois", agent: 1)
        app.router.tab = .files
        try await pause(3)
        try await inBothThemes("files-grid")
        for width in [640.0, 1600] {
            resize(width)
            try await pause()
            shoot("files-\(Int(width))")
        }
        resize(1080)
        UserDefaults.standard.set("list", forKey: Preferences.filesLayout)
        try await inBothThemes("files-list")
        print(tree().joined(separator: "\n"))
        UserDefaults.standard.removeObject(forKey: Preferences.filesLayout)
    }

    static func explore(_ app: AppModel) async throws {
        let client = try await fresh(app)
        let hold = "window-\(newID().prefix(6))"
        let first = try await talk(client, "SAY Lundi, dos et biceps. Mercredi, jambes.", "Programme de la semaine", agent: 1)
        let locked = try await talk(client, "SAY Voici ton relevé.", "Papiers", agent: 0)
        try await talk(client, "SAY **Trois** idées à retenir, et `un` bout de code.", "Article sur le sommeil, avec un titre assez long pour être coupé", agent: 2)
        let work = try await talk(client, "HOLD \(hold)", "Sauvegardes", waits: false)
        client.change([first], ConversationChanges(pinned: true))
        client.change([locked], ConversationChanges(locked: true))
        try await Trial.eventually("not at work") { try client.store.conversations(.all).contains { $0.id == work && $0.isAtWork } }
        app.router.go(to: .chat(.init(id: first)))
        try await pause(1)
        for item in NSApp.mainMenu?.items ?? [] {
            print("[\(item.title)]")
            if let menu = item.submenu { menu.delegate?.menuNeedsUpdate?(menu); menu.update() }
            for sub in item.submenu?.items ?? [] where !sub.isHidden { print("   \(sub.title) \(sub.keyEquivalentModifierMask.rawValue >> 17):\(sub.keyEquivalent) \(sub.isEnabled)") }
        }
        try await inBothThemes("window")
        _ = tree(); try await pause(1); print(tree().joined(separator: "\n"))
        print("menu n:", press("n"), WindowState.shared.isChoosing)
        try await pause()
        for (name, isDark) in [("rows-light", false), ("rows-dark", true)] {
            let rows = try client.store.conversations(.all)
            await Trial.shoot(VStack(spacing: 0) {
                ForEach(rows) { SidebarRow(row: $0).padding(.horizontal, 10) }
                ForEach(rows) { SidebarRow(row: $0).padding(.horizontal, 10).environment(\.backgroundProminence, .increased).background(Color.accentColor).environment(\.colorScheme, .dark) }
            }.environment(client), name, CGSize(width: 290, height: 440), isDark: isDark)
        }
        shoot("picker", NSApp.windows.first { $0.className.contains("Popover") })
        print(WindowState.shared.isChoosing, NSApp.windows.map { "\(type(of: $0)) \($0.isVisible)" }, NSApp.isActive, NSApp.keyWindow as Any)
        print("badge", NSApp.dockTile.badgeLabel ?? "none")
        try Data().write(to: URL(filePath: ProcessInfo.processInfo.environment["SUBA_TRIAL_FOLDER"]!).appending(path: "fakes/\(hold).released"))
    }
}
#endif
