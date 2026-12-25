import AppKit
import Observation

/// Whether somebody may be looking: not while the screen sleeps, nor while the session is locked.
@MainActor @Observable
final class Presence: NSObject {
    static let shared = Presence()

    private(set) var isAway = false
    /// How many times the user left: even when they are back before anyone looks.
    private(set) var departures = 0
    @ObservationIgnored private var isLocked = false
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []

    private override init() {
        super.init()
        let workspace = NSWorkspace.shared.notificationCenter
        follow(workspace, NSWorkspace.screensDidSleepNotification, isAway: true)
        follow(workspace, NSWorkspace.screensDidWakeNotification, isAway: false)
        follow(workspace, NSWorkspace.sessionDidResignActiveNotification, isAway: true)
        follow(workspace, NSWorkspace.sessionDidBecomeActiveNotification, isAway: false)
        // At once, or an app that is not in front could hear of both together, when the user is back.
        for (name, action) in [("com.apple.screenIsLocked", #selector(locked)), ("com.apple.screenIsUnlocked", #selector(unlocked))] {
            DistributedNotificationCenter.default().addObserver(self, selector: action, name: .init(name), object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    private func follow(_ center: NotificationCenter, _ name: Notification.Name, isAway: Bool) {
        tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.change(isAway) }
        })
    }

    @objc private func locked() {
        isLocked = true
        change(true)
    }

    @objc private func unlocked() {
        isLocked = false
        change(false)
    }

    /// The screen wakes before the session is unlocked.
    private func change(_ isAway: Bool) {
        if isAway { departures += 1 }
        self.isAway = isAway || isLocked
    }
}
