import AppKit
import CoreGraphics
import Observation

/// Whether somebody may be looking: not while the screen sleeps, nor while the session is locked, nor once nothing has been touched for
/// a while.
@MainActor @Observable
final class Presence: NSObject {
    static let shared = Presence()

    private(set) var isAway = false
    /// How many times the user left: even when they are back before anyone looks.
    private(set) var departures = 0
    /// The Mac is on, without anybody. Not a departure: a long reading must not lock a conversation.
    private(set) var isIdle = false
    /// A part of the window shows, behind that of another app or not.
    private(set) var isInSight = false
    /// How long ago the keyboard or the mouse was last touched, in any app. The trials have their own.
    @ObservationIgnored var untouched: () -> TimeInterval = {
        CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0
    } {
        didSet { watch() }
    }
    @ObservationIgnored private var watching: Task<Void, Never>?
    static let idleAfter: TimeInterval = 120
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
        tokens.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        })
        look()
        watch()
    }

    /// macOS tells nobody that the user has stopped, nor that they are back.
    private func watch() {
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled, let self {
                let left = Self.idleAfter - untouched()
                if isIdle != (left <= 0) { isIdle = left <= 0 }
                try? await Task.sleep(for: .seconds(left <= 0 ? 2 : max(left, 1)), tolerance: .seconds(1))
            }
        }
    }

    private func look() {
        let shows = NSApp.windows.contains { $0.identifier?.rawValue == SubaMacApp.window && $0.occlusionState.contains(.visible) }
        if isInSight != shows { isInSight = shows }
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
