import SubaCore
import SubaUI
import SwiftUI

@main
struct SubaMacApp: App {
    static let window = "main"
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Suba", id: Self.window) { RootView(app: .shared) }
            .defaultSize(width: 1080, height: 760)
            .commands { Menus(app: .shared, window: .shared) }
        Settings { SettingsWindow(app: .shared) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isLeaving = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await countUnread() }
        Task { await followRemoval() }
        #if DEBUG
        if Trial.isAsked { return Trial.start() }
        #endif
        AppModel.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { await AppModel.shared.client?.reconnect() }
        }
    }

    /// This Mac was removed from another device: everything goes at once, whether its window is there or not.
    private func followRemoval() async {
        for await isRemoved in Observations({ AppModel.shared.client?.isRemoved == true }) where isRemoved { await AppModel.shared.unpair(.removed) }
    }

    /// On the icon in the Dock, the window closed or not.
    private func countUnread() async {
        var counting: Task<Void, Never>?
        for await client in Observations({ AppModel.shared.client }) {
            counting?.cancel()
            NSApp.dockTile.badgeLabel = nil
            guard let store = client?.store else { continue }
            counting = Task {
                do {
                    for try await count in store.followingUnread() where !Task.isCancelled {
                        NSApp.dockTile.badgeLabel = count > 0 ? count.formatted() : nil
                    }
                } catch {}
            }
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
            // Together: a server that does not answer the first must not keep the messages that wait from macOS.
            async let closed: Void = client.closeEveryIncognito()
            async let paused: Void = client.pause()
            _ = await (closed, paused)
            leave()
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            leave()
        }
        return .terminateLater
    }
}
