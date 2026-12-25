import SubaCore
import SubaUI
import SwiftUI

@main
struct SubaMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Suba", id: "main") { RootView(app: .shared) }
            .defaultSize(width: 1080, height: 760)
        Settings { SettingsWindow(app: .shared) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isLeaving = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if Trial.isAsked { return Trial.start() }
        #endif
        AppModel.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { await AppModel.shared.client?.reconnect() }
        }
    }

    /// The agents go on, and the answers come in: the window is there again, up to date, at the next click on the icon.
    func applicationShouldTerminateAfterLastWindowClosed(_ application: NSApplication) -> Bool { false }

    /// Hands over to macOS what has not left yet. A server that does not answer must not hold the Mac back.
    func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        guard let client = AppModel.shared.client, !isLeaving else { return .terminateNow }
        isLeaving = true
        var hasReplied = false
        func leave() {
            guard !hasReplied else { return }
            hasReplied = true
            application.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await client.pause()
            leave()
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            leave()
        }
        return .terminateLater
    }
}
