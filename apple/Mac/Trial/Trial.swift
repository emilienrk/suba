#if DEBUG
import AppKit
import SubaCore
import SwiftUI

/// The app that tries itself, for the tests on a Mac that somebody uses: neither the mouse nor the screen is taken. `SUBA_TRIAL` is the
/// name of a scenario, and `SUBA_TRIAL_HOME` the folder that takes the place of the user's, where the pictures go too.
@MainActor
enum Trial {
    typealias Scenario = (AppModel) async throws -> Void

    struct Failure: Error { let words: String }

    private static let environment = ProcessInfo.processInfo.environment
    static var isAsked: Bool { environment["SUBA_TRIAL"] != nil }
    static let home = URL(filePath: environment["SUBA_TRIAL_HOME"] ?? NSTemporaryDirectory(), directoryHint: .isDirectory)

    /// Each part of the app has its own, in a file of this folder.
    private static let scenarios: [String: Scenario] = [
        ["pairing": pairing, "list": ListTrial.run, "hover": ListTrial.hover, "wheel": ListTrial.wheel, "asides": ListTrial.asides, "once": ListTrial.asidesOnce], WindowTrial.scenarios, SettingsTrial.scenarios, ChatTrial.scenarios, PictureTrial.scenarios, SubAgentsTrial.scenarios, NeutralTrial.scenarios,
    ].reduce(into: [:]) { $0.merge($1) { $1 } }

    private static var activity: (any NSObjectProtocol)?

    static func start() {
        setvbuf(stdout, nil, _IONBF, 0)
        // AppKit would catch its own exceptions, and a scenario would stop without a word.
        NSSetUncaughtExceptionHandler { print("exception: \($0.reason ?? $0.name.rawValue)") }
        // Each scenario opens what it needs.
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true, Preferences.lastPlace: Router.Tab.discussions.rawValue])
        NSApp.setActivationPolicy(.accessory)
        // Behind the others, macOS would let it nap in the middle of a wait.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "trial")
        for window in NSApp.windows { window.orderBack(nil) }
        // Nobody may be at the Mac, and the app would think that nothing is read.
        Presence.shared.untouched = { 0 }
        Task {
            var status: Int32 = 0
            for name in (environment["SUBA_TRIAL"] ?? "").split(separator: ",").map(String.init) {
                do {
                    guard let scenario = scenarios[name] else { throw Failure(words: "unknown") }
                    try await scenario(.shared)
                    print("passed \(name)")
                } catch {
                    print("failed \(name): \((error as? Failure)?.words ?? "\(error)")")
                    status = 1
                }
            }
            exit(status)
        }
    }

    // MARK: For the scenarios

    static func eventually(_ what: String, _ seconds: Double = 15, _ condition: () async throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while try await !condition() {
            guard ContinuousClock.now < end else { throw Failure(words: what) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    static func check(_ what: String, _ condition: Bool) throws {
        if !condition { throw Failure(words: what) }
    }

    /// Pairs with the trial server, whose link is in `SUBA_TRIAL_LINK`.
    static func pair(_ app: AppModel) async throws -> Client {
        if let client = app.client { return client }
        guard let link = environment["SUBA_TRIAL_LINK"].flatMap(URL.init) else { throw Failure(words: "no link") }
        app.open(link)
        try await eventually("not paired") { app.client?.isConnected == true }
        return app.client!
    }

    /// A picture of a view that AppKit draws by itself, in a window of its own. Glass and scroll views of SwiftUI stay empty.
    static func shoot(_ view: some View, _ name: String, _ size: CGSize, isDark: Bool = false) async {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.contentViewController = NSHostingController(rootView: view.frame(width: size.width, height: size.height))
        window.setContentSize(size)
        window.orderBack(nil)
        try? await Task.sleep(for: .seconds(1))
        window.contentView.map { save(picture(of: $0), name) }
        window.close()
    }

    static func picture(of view: NSView) -> CGImage? {
        view.layoutSubtreeIfNeeded()
        guard let map = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: map)
        return map.cgImage
    }

    static func save(_ image: CGImage?, _ name: String) {
        guard let image else { return print("no picture: \(name)") }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: home.appending(path: "\(name).png"))
    }

    // MARK: The first scenario

    private static func pairing(_ app: AppModel) async throws {
        let client = try await pair(app)
        var message = OutgoingMessage(text: "SAY bonjour du Mac")
        message.agent = client.agents.first?.id
        try client.send(message, to: newID())
        try await eventually("no answer") {
            try client.store.conversations(.personal).contains { $0.conversation.preview.contains("bonjour du Mac") && $0.conversation.unread > 0 }
        }
        for row in try client.store.conversations(.personal) { print("  «\(row.conversation.name)»: \(row.conversation.preview)") }
        try check("no device name", client.device?.name.isEmpty == false)
    }
}
#endif
