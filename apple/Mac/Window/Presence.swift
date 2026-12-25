import AppKit
import Observation

/// Whether somebody may be looking: not while the screen sleeps, nor while the session is locked.
@MainActor @Observable
final class Presence {
    static let shared = Presence()

    private(set) var isAway = false
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []

    private init() {
        let workspace = NSWorkspace.shared.notificationCenter, session = DistributedNotificationCenter.default()
        follow(workspace, NSWorkspace.screensDidSleepNotification, isAway: true)
        follow(workspace, NSWorkspace.screensDidWakeNotification, isAway: false)
        follow(workspace, NSWorkspace.sessionDidResignActiveNotification, isAway: true)
        follow(workspace, NSWorkspace.sessionDidBecomeActiveNotification, isAway: false)
        follow(session, .init("com.apple.screenIsLocked"), isAway: true)
        follow(session, .init("com.apple.screenIsUnlocked"), isAway: false)
    }

    private func follow(_ center: NotificationCenter, _ name: Notification.Name, isAway: Bool) {
        tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed(name, isAway) }
        })
    }

    /// The screen wakes before the session is unlocked.
    private func changed(_ name: Notification.Name, _ isAway: Bool) {
        if name.rawValue == "com.apple.screenIsLocked" { isLocked = true }
        if name.rawValue == "com.apple.screenIsUnlocked" { isLocked = false }
        self.isAway = isAway || isLocked
    }

    @ObservationIgnored private var isLocked = false
}
