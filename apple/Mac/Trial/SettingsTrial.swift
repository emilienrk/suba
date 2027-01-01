#if DEBUG
import AppKit
import Network
import SubaCore
import SubaUI
import SwiftUI

/// What VoiceOver sees of a window, and what it can do there: the handle that SwiftUI gives on its views, without the mouse.
@MainActor
struct Screen {
    let window: NSWindow

    struct Element {
        let object: NSObject
        var role: String { ask("accessibilityRole") as? String ?? "" }
        var identifier: String { ask("accessibilityIdentifier") as? String ?? "" }
        var label: String { ask("accessibilityLabel") as? String ?? "" }
        var value: String { ask("accessibilityValue").map { "\($0)" } ?? "" }
        var title: String { ask("accessibilityTitle") as? String ?? "" }
        var children: [Element] { (ask("accessibilityChildren") as? [NSObject] ?? []).map(Element.init) }

        func ask(_ name: String) -> Any? {
            let selector = Selector(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }

        @MainActor func press() {
            if let button = object as? NSControl { button.performClick(nil) } else { object.perform(NSSelectorFromString("accessibilityPerformPress")) }
        }
    }

    init(_ window: NSWindow) {
        self.window = window
        for name in ["AXEnhancedUserInterface", "AXManualAccessibility"] {  // SwiftUI says nothing before somebody asks
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: name)
        }
    }

    /// The sheet that is in front, if there is one.
    var front: NSWindow { window.attachedSheet?.attachedSheet ?? window.attachedSheet ?? window }

    var elements: [Element] {
        var found: [Element] = []
        func walk(_ element: Element) {
            found.append(element)
            if !(element.object is NSTableView) { element.children.forEach(walk) }
        }
        walk(Element(object: front))
        for item in front.toolbar?.items ?? [] { if let view = item.view { walk(Element(object: view)) } }
        return found
    }

    /// Its identifier, or its words.
    func all(_ name: String) -> [Element] {
        elements.filter { $0.identifier == name || $0.label == name || $0.value == name || $0.title == name }
    }

    func has(_ words: String) -> Bool { elements.contains { [$0.label, $0.value, $0.title].contains { $0.contains(words) } } }

    func find(_ name: String) async throws -> Element {
        var found: Element?
        try await Trial.eventually("not on the screen: \(name)") {
            found = all(name).last { $0.role != "AXStaticText" && $0.role != "AXHeading" }
            return found != nil
        }
        return found!
    }

    func press(_ name: String) async throws {
        try await find(name).press()
        try await Task.sleep(for: .milliseconds(300))
    }

    /// In the place of what a field holds.
    func type(_ text: String, in name: String) async throws {
        let object = try await find(name).object, view = (object as? NSCell)?.controlView ?? object as? NSView
        guard let view, front.makeFirstResponder(view), let editor = (view as? NSTextView) ?? (front.firstResponder as? NSTextView) else {
            throw Trial.Failure(words: "\(name) takes no text")
        }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(200))
    }

    func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: front.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { continue }
            if type == .keyUp || !front.performKeyEquivalent(with: event) { front.sendEvent(event) }
        }
        try await Task.sleep(for: .milliseconds(500))
    }

    func shoot(_ name: String) async throws {
        try await Task.sleep(for: .seconds(0.8))
        Trial.save((front.contentView?.superview ?? front.contentView).flatMap(Trial.picture), name)
    }
}

/// The road to the trial server, which can be cut.
@MainActor
private final class Road {
    let port: UInt16
    private let target: UInt16
    private var listener: NWListener?
    private var links: [NWConnection] = []

    init(to target: UInt16, by port: UInt16) { (self.target, self.port) = (target, port) }

    func open() async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] from in
            MainActor.assumeIsolated { self?.join(from) }
        }
        listener.start(queue: .main)
        self.listener = listener
        try await Trial.eventually("the port \(port) is taken") { listener.state == .ready }
    }

    private func join(_ from: NWConnection) {
        let to = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: target)!, using: .tcp)
        links += [from, to]
        for link in [from, to] { link.start(queue: .main) }
        Self.pump(from, to)
        Self.pump(to, from)
    }

    func close() {
        listener?.cancel()
        links.forEach { $0.forceCancel() }
        (listener, links) = (nil, [])
    }

    private nonisolated static func pump(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isOver, error in
            guard error == nil, !isOver || data != nil else { return to.cancel() }
            to.send(content: data, completion: .contentProcessed { if $0 == nil { pump(from, to) } })
        }
    }
}

/// The settings and the pairing.
@MainActor
enum SettingsTrial {
    static let scenarios: [String: Trial.Scenario] = [
        "pair-link": pairByLink, "pair-silent": pairWithASilentServer, "pair-removed": removedByTheServer, "pair-undo": unpair,
        "settings-agent": agent, "settings-secret": secret, "settings-login": login, "settings-providers": providers, "settings-export": export, "settings-models": models, "settings-pages": pages, "settings-sheets": sheets,
    ]

    private static let environment = ProcessInfo.processInfo.environment
    private static let folder = URL(filePath: environment["SUBA_TRIAL_FOLDER"] ?? "", directoryHint: .isDirectory)

    /// The real window, behind the others.
    private static func settings(_ app: AppModel) async throws -> Screen {
        try await Trial.eventually("the main window is not there") { app.router.showsSettings != nil }
        app.router.showsSettings?()
        return try await screen("Settings")
    }

    private static func screen(_ name: String) async throws -> Screen {
        var found: NSWindow?
        try await Trial.eventually("no window \(name)") {
            found = NSApp.windows.first { $0.identifier?.rawValue.contains(name) == true && $0.isVisible }
            return found != nil
        }
        found!.orderBack(nil)
        return Screen(found!)
    }

    private static func dress(_ isDark: Bool) { NSApp.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) }

    /// What the window does not draw: the rows of its sidebar.
    private static func shootSidebar(_ window: NSWindow, _ name: String) {
        func find(_ view: NSView?) -> NSTableView? { (view as? NSTableView) ?? view?.subviews.lazy.compactMap(find).first }
        guard let table = find(window.contentView) else { return print("  no sidebar") }
        let size = table.bounds.size
        guard let context = CGContext(
            data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: window.effectiveAppearance.name == .darkAqua ? 0.15 : 0.95, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1e5, height: 1e5))
        context.scaleBy(x: 2, y: 2)
        for index in 0..<table.numberOfRows {
            guard let row = table.rowView(atRow: index, makeIfNecessary: true), let image = Trial.picture(of: row) else { continue }
            let frame = table.rect(ofRow: index)
            context.draw(image, in: CGRect(x: 0, y: size.height - frame.maxY, width: frame.width, height: frame.height))
        }
        Trial.save(context.makeImage(), name)
    }

    // MARK: The pairing

    /// A link of `suba pair`, by another address if one is given.
    private static func link(port: UInt16? = nil, folder: URL = folder) async throws -> String {
        let connection = NWConnection(to: .unix(path: folder.appending(path: "suba/daemon.sock").path()), using: .tcp)
        defer { connection.cancel() }
        connection.start(queue: .main)
        connection.send(content: Data("{\"op\": \"pair\"}\n".utf8), completion: .idempotent)
        let answer: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: error ?? .posix(.ENODATA)) }
            }
        }
        struct Answer: Decodable { var code: String }
        let code = try JSONDecoder().decode(Answer.self, from: answer).code
        return try link(url: "http://127.0.0.1:\(port ?? server)", code: code)
    }

    private static func link(url: String, code: String) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: ["url": url, "code": code, "headers": [:]])
        return "suba://pair#" + json.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    /// The port of the trial server, from the link that the script gives.
    private static var server: UInt16 {
        environment["SUBA_TRIAL_LINK"].flatMap(URL.init).flatMap(PairingLink.init)?.url.port.map(UInt16.init) ?? 0
    }

    private static func pairByLink(_ app: AppModel) async throws {
        let screen = try await screen("main")
        for look in ["light", "dark"] {
            dress(look == "dark")
            try await screen.shoot("pair-\(look)")
        }
        try await screen.type("bonjour tout le monde", in: "link")
        try Trial.check("not said", screen.has("Ce n’est pas un lien"))
        let link = try await link()
        try await screen.type(String(link.dropLast(20)), in: "link")
        try Trial.check("half a link stays on the screen", screen.all("link").first?.value == "")
        // As a terminal cuts it.
        try await screen.type(link.prefix(40) + "\n  " + link.dropFirst(40), in: "link")
        try await Trial.eventually("not paired") { app.client?.isConnected == true }
        try Trial.check("its link stays", app.link == nil)

        await app.unpair(.asked)
        try await screen.type(link, in: "link")
        try await Trial.eventually("a code that was used is not refused") { screen.has("Ce code a expiré, ou il a déjà servi.") }
        try Trial.check("its link is on the screen", screen.all("link").first?.value == "" && !screen.has("suba://pair#ey"))
        try await screen.shoot("pair-used")
        _ = try await Trial.pair(app)
    }

    /// The road is closed at first, and opens while the screen says why nothing answers.
    private static func pairWithASilentServer(_ app: AppModel) async throws {
        let screen = try await screen("main"), road = Road(to: server, by: server + 1_000)
        try await screen.type(try await link(port: road.port), in: "link")
        try await Trial.eventually("the silence is not said") { screen.has("Le serveur ne répond pas") && screen.has("127.0.0.1:\(road.port)") }
        for look in ["light", "dark"] {
            dress(look == "dark")
            try await screen.shoot("pair-silent-\(look)")
        }
        try await screen.press("retry")
        try await Trial.eventually("the silence is not said again") { screen.has("Le serveur ne répond pas") }
        try await road.open()
        try await Trial.eventually("not paired by itself", 40) { app.client?.isConnected == true }

        // Paired, then without its server.
        let settings = try await settings(app)
        road.close()
        app.router.open(.usage)
        try await Trial.eventually("not said offline", 20) { settings.has("Hors connexion") && settings.has("Le serveur est injoignable.") }
        try await settings.shoot("offline-usage")
        app.router.open(.server)
        try await settings.press("Délier ce Mac")
        try await settings.shoot("dialog-unpair")
        try await settings.press("Délier")
        try await Trial.eventually("not said unreachable", 30) { settings.has("Le serveur est injoignable") }
        try await settings.press("Annuler")
        try Trial.check("unpaired all the same", app.client != nil)
        try await road.open()
        try await Trial.eventually("not back", 60) { app.client?.isConnected == true && !settings.has("Hors connexion") }
        await app.unpair(.asked)
        road.close()
    }

    /// As from another device.
    private static func removedByTheServer(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await screen("main"), settings = try await settings(app)
        try await client.api.removeDevice(client.api.pairing.device)
        try await Trial.eventually("it does not know", 30) { app.client == nil }
        try await Trial.eventually("not said") { screen.has("Le serveur ne connaît plus ce Mac.") }
        try await screen.shoot("pair-goodbye")
        try Trial.check("the settings are still there", settings.has("Ce Mac n’est relié à aucun serveur"))
        try await settings.shoot("settings-unpaired")
    }

    private static func unpair(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), settings = try await settings(app), word = "pamplemousse\(Int.random(in: 1_000...9_999))"
        var message = OutgoingMessage(text: "SAY \(word)")
        message.agent = client.agents.first?.id
        try client.send(message, to: newID())
        try await Trial.eventually("no answer") { try client.store.conversations(.personal).contains { $0.conversation.preview.contains(word) } }
        let device = client.api.pairing.device
        try await Trial.eventually("the search in the files finds nothing") { try !files(with: word).isEmpty && !files(with: device).isEmpty }
        app.router.open(.server)
        try await settings.press("Délier ce Mac")
        try await settings.press("Délier")
        try await Trial.eventually("still paired") { app.client == nil }
        try await Task.sleep(for: .seconds(2))
        try Trial.check("the server is still in \(try files(with: device))", try files(with: device).isEmpty)
        try Trial.check("the conversation is still in \(try files(with: word))", try files(with: word).isEmpty)
        try Trial.check("its credentials are still there", Credentials.load() == nil)
    }

    /// Those of the trial folder where a text is, in UTF-8 or in UTF-16.
    private static func files(with text: String) throws -> [String] {
        let words = [Data(text.utf8), text.data(using: .utf16LittleEndian)!]
        return (FileManager.default.enumerator(at: Trial.home, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { file in
            guard let content = try? Data(contentsOf: file) else { return false }
            return words.contains { content.range(of: $0) != nil }
        }
        .map(\.lastPathComponent)
    }

    // MARK: The agents

    private static func agent(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await settings(app), number = Int.random(in: 1_000...9_999), name = "Coach \(number)"
        try Trial.check("the window cannot be resized", screen.window.styleMask.contains(.resizable))
        try Trial.check("the name is about to be typed over", !(screen.window.firstResponder is NSText))
        print("  opens at \(screen.window.frame.size)")

        app.router.open(.newAgent)
        try await Trial.eventually("no page") { screen.has("Nouvel agent") }
        try await screen.type(name, in: "Nom")
        try await screen.type("Prépare les séances", in: "À quoi il sert")
        try await screen.type("Tu es direct.\n\nTrois phrases au plus.", in: "instructions")
        try await screen.press("Changer l’avatar")
        guard let popover = NSApp.windows.first(where: { "\(Swift.type(of: $0))".contains("Popover") && $0.isVisible }) else { throw Trial.Failure(words: "no avatars") }
        try await Screen(popover).press("Turquoise")
        try await Screen(popover).press("dumbbell")
        try await Screen(popover).shoot("avatar")
        try await screen.key("\u{1b}", 53)
        popover.close()

        // Another page, and another window, do not lose it.
        app.router.open(.secrets)
        try await Trial.eventually("no secrets") { screen.has("Ajouter un secret") }
        shootSidebar(screen.window, "sidebar-changed")
        screen.window.close()
        try await Task.sleep(for: .seconds(1))
        _ = try await settings(app)
        app.router.open(.newAgent)
        try await Trial.eventually("what was typed is lost") { screen.has(name) && screen.has("Trois phrases au plus.") }
        try await screen.shoot("agent-typed")
        try await screen.press("Créer")
        try await Trial.eventually("not made") { client.agents.contains { $0.name == name } }
        let id = client.agents.first { $0.name == name }!.id, made = try await client.api.agent(id)
        try Trial.check("made otherwise: \(made)", made.avatar == .init(symbol: "dumbbell", color: "#0f766e") && made.description == "Prépare les séances"
                        && made.instructions?.contains("Tu es direct.\n\nTrois phrases") == true)
        try await Trial.eventually("its page does not show") { app.router.settings == [.agent(id)] && screen.has(name) }
        app.router.open(.newAgent)
        try await Trial.eventually("the next one does not start from nothing") { screen.has("Nouvel agent") && !screen.has(name) }

        // Changed, on two pages at once.
        app.router.open(.agent(id))
        try await Trial.eventually("no page") { screen.has(name) }
        try await screen.press("terminal")
        try await screen.type("/nulle/part", in: "folder")
        app.router.open(.agent("assistant"))
        try await Trial.eventually("no page") { !screen.has(name) }
        app.router.open(.agent(id))
        try await Trial.eventually("the change is lost") { screen.has("/nulle/part") }
        try await screen.shoot("agent-changed")
        try await screen.key("s", 1, .command)
        try await Trial.eventually("not refused") { screen.has("le dossier « /nulle/part » existe") }
        try await screen.shoot("dialog-refused")
        try await screen.press("OK")
        try await screen.type("", in: "folder")
        try await screen.press("Enregistrer")
        try await Trial.eventually("not saved") { try await client.api.agent(id).terminal }
        try await Trial.eventually("still to be saved") { screen.all("Enregistrer").isEmpty }
        try await screen.type("Autre", in: "Nom")
        try await screen.press("Annuler")
        try await screen.shoot("dialog-abandon")
        try await screen.press("Abandonner")
        try await Trial.eventually("not abandoned") { screen.has(name) && screen.all("Annuler").isEmpty }

        try drop(screen.window, row: 1 + client.agents.firstIndex { $0.id == id }!, at: 0)  // after the title of the section
        try await Trial.eventually("not moved: \(client.agents.map(\.name))") { client.agents.first?.id == id }

        app.router.settings = []
        try await Trial.eventually("no page") { screen.has(name) }
        try drop(screen.window, row: 1, at: 2)
        try await Trial.eventually("not moved back") { client.agents.first?.id != id }
        try await Task.sleep(for: .seconds(1))
        try Trial.check("its page has gone with its place", screen.has(name))
        try await screen.press("Supprimer cet agent")
        try await screen.shoot("dialog-delete")
        try await screen.press("Supprimer")
        try await Trial.eventually("still there") { client.agent(id) == nil }
        try await Trial.eventually("its page stays") { app.router.settings != [.agent(id)] && !screen.has(name) }
        try Trial.check("the window is closed", screen.window.isVisible)
    }

    /// Drags a row of the sidebar, as AppKit tells it to the list: a real drag would take the mouse.
    private static func drop(_ window: NSWindow, row: Int, at index: Int) throws {
        func find(_ view: NSView?) -> NSOutlineView? { (view as? NSOutlineView) ?? view?.subviews.lazy.compactMap(find).first }
        guard let list = find(window.contentView), let item = list.item(atRow: row), let source = list.dataSource else { throw Trial.Failure(words: "no list") }
        let parent = list.parent(forItem: item), drag = Drag(list)
        guard let writer = source.outlineView?(list, pasteboardWriterForItem: item) else { throw Trial.Failure(words: "the row does not move") }
        drag.draggingPasteboard.writeObjects([writer])
        drag.item = NSDraggingItem(pasteboardWriter: writer)
        source.outlineView?(list, draggingSession: NSDraggingSession(), willBeginAt: .zero, forItems: [item])
        _ = source.outlineView?(list, validateDrop: drag, proposedItem: parent, proposedChildIndex: index)
        try Trial.check("the list refuses it", source.outlineView?(list, acceptDrop: drag, item: parent, childIndex: index) == true)
    }

    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard.withUniqueName()
        let draggingDestinationWindow: NSWindow?
        let draggingSource: Any?
        let draggingSourceOperationMask: NSDragOperation = [.move, .generic]
        let draggingLocation = NSPoint.zero, draggedImageLocation = NSPoint.zero
        let draggedImage: NSImage? = nil
        let draggingSequenceNumber = 1
        var item: NSDraggingItem?
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        let springLoadingHighlight = NSSpringLoadingHighlight.none

        @MainActor init(_ list: NSView) {
            draggingDestinationWindow = list.window
            draggingSource = list
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            var stop = ObjCBool(false)
            if let item { block(item, 0, &stop) }
        }
        func resetSpringLoading() {}
    }

    // MARK: The secrets

    private static func secret(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await settings(app), number = Int.random(in: 1_000...9_999)
        let name = "TOKEN_\(number)", first = "pamplemousse\(number)", second = "clementine\(number)", vault = folder.appending(path: "suba/vault.enc")
        func encrypted() throws -> Data { try Data(contentsOf: vault) }
        app.router.open(.secrets)
        try await screen.press("Ajouter un secret")
        try await screen.key("\u{1b}", 53)
        try await Trial.eventually("escape does not cancel") { screen.window.attachedSheet == nil }
        try await screen.press("Ajouter un secret")
        try await screen.type(name, in: "name")
        try await screen.type(first, in: "value")
        try await screen.shoot("sheet-secret")
        try await screen.key("\r", 36)
        try await Trial.eventually("the return key does not save") { screen.window.attachedSheet == nil && screen.has(name) }
        let original = try encrypted()
        try Trial.check("unencrypted value", original.range(of: Data(first.utf8)) == nil)
        app.router.settings = [.secrets, .secret(name)]
        try await Trial.eventually("no page") { screen.has("Agents qui le reçoivent") }
        screen.elements.first { $0.role == "AXCheckBox" }?.press()
        try await Trial.eventually("not given") { try await client.api.agent(client.agents[0].id).secrets.contains(name) }
        try await screen.type(second, in: "value")
        try await screen.press("Remplacer la valeur")
        try await Trial.eventually("not replaced") { try screen.has("Remplacée") && encrypted() != original }
        try await screen.shoot("secret")
        try await Task.sleep(for: .seconds(2))
        for value in [first, second] { try Trial.check("its value is in \(try files(with: value))", try files(with: value).isEmpty) }
        try Trial.check("its name is in no file", try !files(with: name).isEmpty)
        try await screen.press("Supprimer ce secret")
        try await screen.press("Supprimer")
        try await Trial.eventually("still there") { try await !client.api.secrets().contains { $0.name == name } && app.router.settings == [.secrets] }
        try Trial.check("the window is closed", screen.window.isVisible)
    }

    // MARK: The engines

    private static func set(_ mode: String, _ engine: String) throws {
        try Data(mode.utf8).write(to: folder.appending(path: "fakes/\(engine).mode"))
    }

    /// All but the page itself, which would open in the browser of whoever uses this Mac.
    private static func login(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await settings(app), approved = folder.appending(path: "fakes/approved")
        for engine in ["claude", "codex", "opencode"] { try set("logged-out", engine) }
        defer {
            for engine in ["claude", "codex", "opencode"] { try? set("ok", engine) }
            try? FileManager.default.removeItem(at: approved)
        }
        app.router.open(.usage)
        _ = try await screen.find("reconnect claude")
        try await screen.shoot("usage-logged-out")
        try await screen.press("reconnect claude")
        _ = try await screen.find("open")
        try await screen.shoot("sheet-login")
        try await screen.type("mauvais", in: "answer")
        try await screen.key("\r", 36)
        try await Trial.eventually("a wrong code is taken", 25) { screen.has("Recommencer") }
        try await screen.shoot("sheet-login-failed")
        try await screen.press("Recommencer")
        _ = try await screen.find("open")
        try await screen.type("good#code", in: "answer")
        try await screen.press("Valider")
        try await Trial.eventually("not signed in", 25) { screen.has("Claude est connecté") }
        try await screen.shoot("sheet-login-done")
        try await screen.press("Terminé")
        try await Trial.eventually("the page still says it", 25) { screen.window.attachedSheet == nil && screen.all("reconnect claude").isEmpty }

        // The code to enter on the page. Escape gives up on the server too.
        try await screen.press("reconnect codex")
        try await Trial.eventually("no code", 25) { screen.has("6VSI-GCVPT") }
        try await screen.shoot("sheet-login-code")
        try await screen.key("\u{1b}", 53)
        try await Trial.eventually("escape does not close") { screen.window.attachedSheet == nil }
        try await Trial.eventually("the server still waits") {
            do { _ = try await client.api.login("codex"); return false } catch let error as APIError { return error.code == .notFound }
        }
        try await screen.press("reconnect opencode")
        try await screen.press("GitHub Copilot")
        try await Trial.eventually("no code", 25) { screen.has("F421-CE83") }
        try Data().write(to: approved)
        try await Trial.eventually("not signed in", 25) { screen.has("opencode est connecté") }
        try await screen.press("Terminé")
    }

    private static func providers(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await settings(app)
        func serving() async throws -> String? { try await client.api.providers(of: "opencode").connected.first { $0.provider == "acme" && $0.active }?.id }
        app.router.open(.usage)
        try await screen.press("providers opencode")
        try await Trial.eventually("no providers", 25) { screen.has("Réglé sur le serveur") }
        try await screen.press("Ajouter une clé")
        try await screen.press("Acme")
        _ = try await screen.find("value")
        try await screen.type("pamplemousse", in: "value")
        try await screen.shoot("sheet-provider-new")
        try await screen.press("Ajouter la clé")
        try await Trial.eventually("not saved", 25) { screen.has("Clé enregistrée. Elle sera vérifiée à la première réponse.") && screen.window.attachedSheet == nil }
        let added = try await serving()
        try Trial.check("no key serves", added != nil)
        try await screen.shoot("providers")

        try await screen.press("Ajouter une adresse")
        try await screen.type("Maison", in: "name")
        try await screen.type("http://models.example/v1", in: "url")
        try await Trial.eventually("no warning") { screen.has("Cette adresse n’est pas chiffrée") }
        try await screen.type("http://127.0.0.1:9/v1", in: "url")
        try await Trial.eventually("a warning for this Mac") { !screen.has("Cette adresse n’est pas chiffrée") }
        try await screen.type("llama3:8b\nqwen3", in: "models")
        try await screen.shoot("sheet-address")
        try await screen.press("Enregistrer")
        try await Trial.eventually("not added", 25) { screen.window.attachedSheet == nil && screen.has("http://127.0.0.1:9/v1 · 2 modèles") }
        let made = try await client.api.providers(of: "opencode").added
        try Trial.check("added otherwise: \(made)", made.map(\.models) == [["llama3:8b", "qwen3"]] && made[0].hasKey == false)
        try await screen.shoot("providers-address")

        // The page that leads here follows.
        try set("no-go", "opencode")
        defer { try? set("ok", "opencode") }
        try await screen.press("Maison, http://127.0.0.1:9/v1 · 2 modèles")
        try await screen.press("Retirer ce fournisseur")
        try await screen.press("Retirer")
        try await Trial.eventually("still there", 25) { try await client.api.providers(of: "opencode").added.isEmpty && screen.window.attachedSheet == nil }
        app.router.settings = [.usage]
        try await Trial.eventually("the quotas are those of before", 25) { screen.has("Codex") && !screen.has("Go, semaine") }
        try await client.api.disconnect(added ?? "", from: "opencode")
        // A page that stays open does not ask the server again: another scenario has to find it closed.
        app.router.open(.secrets)
        try await Trial.eventually("the page is still open") { screen.has("Ajouter un secret") }
    }

    // MARK: The export

    private static func export(_ app: AppModel) async throws {
        _ = try await Trial.pair(app)
        let screen = try await settings(app)
        // Otherwise the panel opens on the documents of whoever uses this Mac.
        UserDefaults.standard.set(Trial.home.path(), forKey: "NSNavLastRootDirectory")
        app.router.open(.tidying)
        try await screen.press("Tout exporter")
        try await Trial.eventually("no panel", 30) { screen.front is NSSavePanel }
        guard let panel = screen.front as? NSSavePanel else { return }
        print("  \(type(of: panel)) proposes «\(panel.nameFieldStringValue)»")
        try Trial.check("not its name", panel.nameFieldStringValue.hasPrefix("suba-"))
        let place = Trial.home.appending(path: panel.nameFieldStringValue)
        try Trial.check("the panel is at \(panel.url?.path() ?? "-")", panel.url?.standardizedFileURL == place.standardizedFileURL)
        screen.window.endSheet(panel, returnCode: .OK)
        try await Trial.eventually("not saved") { FileManager.default.fileExists(atPath: place.path()) }
        try await Trial.eventually("a copy stays") { !FileManager.default.fileExists(atPath: URL.temporaryDirectory.appending(path: "Export").path()) }
    }

    // MARK: Sheets that need more than the trial server has

    private static func sheets(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await settings(app)
        let voices = [("fr-FR", "Denise"), ("fr-FR", "Henri"), ("fr-CA", "Sylvie"), ("en-US", "Aria"), ("en-GB", "Sonia"), ("de-DE", "Katja")]
            .map { ["id": "\($0)-\($1)Neural", "name": $1, "language": $0] }
        for look in ["light", "dark"] {
            dress(look == "dark")
            app.router.open(.memory)
            try await screen.press("Ajouter un fait")
            try await screen.shoot("sheet-fact-\(look)")
            try await screen.press("Annuler")
        }
        let parent = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.contentViewController = NSHostingController(rootView: SheetHost(voices: try JSONDecoder().decode([ServerVoice].self, from: JSONEncoder().encode(voices))).environment(client).frame(width: 820, height: 640))
        parent.orderBack(nil)
        try await Trial.eventually("no sheet") { parent.attachedSheet != nil }
        let voice = Screen(parent)
        try await voice.shoot("sheet-voice")
        try await voice.key("\u{1b}", 53)
        try await Trial.eventually("escape does not close") { parent.attachedSheet == nil }
        parent.close()
    }

    private struct SheetHost: View {
        let voices: [ServerVoice]
        @State private var isThere = true
        @State private var voice: String?

        var body: some View { Color.clear.sheet(isPresented: $isThere) { VoiceSheet(voice: $voice, voices: voices) } }
    }

    // MARK: The models

    private static func models(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), screen = try await settings(app)
        await client.loadBackends()
        try await Trial.eventually("no engine", 60) { !client.backends.isEmpty }  // the window may already be asking
        app.router.settings = [.models, .modelsOf("claude")]
        try await screen.press("Cacher Opus 5.5")
        try await Trial.eventually("not hidden") { screen.has("Cachés") && !screen.all("Afficher Opus 5.5").isEmpty }
        try await screen.press("Épingler Opus 5")
        try await Trial.eventually("not pinned") { screen.has("Épinglés") && !screen.all("Ne plus épingler Opus 5").isEmpty }
        guard let claude = client.backends.first(where: { $0.name == "claude" }) else { throw Trial.Failure(words: "no Claude") }
        var choices = client.modelChoices
        choices.setEffort("high", of: claude)
        choices.setEffort("max", for: "claude-opus-5", of: claude)
        client.change(choices) { print("  refused: \($0)") }
        try await Trial.eventually("its effort does not show") { !screen.all("Maximum").isEmpty }
        try await Trial.eventually("not on the server") { try client.store.catalog().settings?.modelChoices == choices }
        try await screen.shoot("models-chosen")
        app.router.settings = [.models, .modelsOf("opencode")]
        try await Trial.eventually("a slug") { screen.has("One") && !screen.has("test/one") }
    }

    // MARK: Every page

    private static func pages(_ app: AppModel) async throws {
        let client = try await Trial.pair(app), window = try await settings(app).window
        await client.loadBackends()
        _ = try await client.api.changeMemory(file: "MEMORY.md", text: "Homelab sous Proxmox\nPréfère les réponses courtes, sans liste quand deux phrases suffisent")
        for look in ["light", "dark"] {
            dress(look == "dark")
            for page in ["agent", "new", "application", "models", "usage", "usage-history", "secrets", "tools", "memory", "memory-history", "tidying", "devices", "server", "engine", "tool", "secret"] {
                app.router.settings = switch page {
                case "agent": []
                case "new": [.newAgent]
                case "engine": [.models, .modelsOf("claude")]
                case "tool": [.tools, .tool(.suba)]
                case "secret": [.secrets, .secret("GITHUB_TOKEN")]
                default: [SettingsPage(link: page)!]
                }
                try await Task.sleep(for: .seconds(1))
                if page == "engine" { try Trial.check("a page inside another does not open", Screen(window).has("Affichés")) }
                try await Screen(window).shoot("\(page)-\(look)")
                if page == "agent" {
                    window.setContentSize(CGSize(width: 820, height: 1_400))
                    try await Screen(window).shoot("agent-all-\(look)")
                    window.setContentSize(CGSize(width: 720, height: 540))
                    try await Screen(window).shoot("agent-small-\(look)")
                    window.setContentSize(CGSize(width: 1_300, height: 700))
                    try await Screen(window).shoot("agent-large-\(look)")
                    window.setContentSize(CGSize(width: 820, height: 640))
                    shootSidebar(window, "sidebar-\(look)")
                }
            }
        }
    }
}
#endif
