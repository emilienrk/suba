import SubaCore
import SubaUI
import UIKit
import UserNotifications

/// Everything that iOS says of our notifications: one comes while the app is open, or the user does something with it. Nothing
/// here opens the app, but touching the notification itself.
@MainActor
final class Notifications: NSObject {
    static let shared = Notifications()

    private(set) var outside: Outside?
    /// Apple's, for this iPhone.
    private(set) var token: Data? { didSet { outside?.registration.token = token } }

    /// At each launch, on the screen or not.
    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        UIApplication.shared.registerForRemoteNotifications()  // the Live Activities need it too, whatever the user allows
        ActivityAction.perform = { await AppModel.shared.wake($0) }
        Task { for await _ in Observations({ AppModel.shared.client }) { follow() } }
    }

    func registered(_ token: Data) {
        self.token = token
    }

    /// For the present client, if this iPhone is paired.
    @discardableResult
    func follow() -> Outside? {
        guard outside?.client !== AppModel.shared.client else { return outside }
        outside?.close()
        outside = AppModel.shared.client.map(Outside.init)
        outside?.registration.token = token
        return outside
    }

    // MARK: Buttons

    private static var categories: Set<UNNotificationCategory> {
        func category(_ name: Notice.Category, _ buttons: [Notice.Button]) -> UNNotificationCategory {
            UNNotificationCategory(identifier: name.rawValue, actions: buttons.map { UNNotificationAction.make($0) }, intentIdentifiers: [])
        }
        return [
            category(.answer, [.reply, .read]), category(.failure, [.retry]), category(.hidden, []),
            // `NotificationContent` replaces these two: the options of the question, or « Ouvrir » for what needs the app.
            category(.question, [.reply]), category(.phone, [.accept, .refuse]),
        ]
    }

    private func received(_ button: Notice.Button, _ typed: String?, _ notice: Notice) async {
        if button == .open { return await open(notice) }
        await AppModel.shared.wake { await $0.press(button, typed, notice) }
    }

    private func open(_ notice: Notice) async {
        AppModel.shared.start()
        // It may be locked since the app was last open: what this iPhone knows of it has to be up to date before it shows.
        if notice.category == .hidden, let client = AppModel.shared.client {
            _ = await client.store.reaches(.seconds(3)) { (try? $0.position(of: notice.message)) != nil }
        }
        AppModel.shared.router.open(conversation: notice.conversation)
    }
}

/// iOS calls these on the main thread, and wants its answer there. The `async` versions give it from another one: UIKit then stops
/// the app.
extension Notifications: @MainActor UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void
    ) {
        let content = response.notification.request.content, button = Notice.Button(id: response.actionIdentifier)
        let typed = (response as? UNTextInputNotificationResponse)?.userText, notice = Notice(category: content.categoryIdentifier, content.userInfo)
        if content.userInfo["probe"] != nil {
            let options = content.userInfo["options"] as? [String] ?? []
            let chosen: String? = if case .option(let place) = button, options.indices.contains(place) { options[place] } else { typed }
            NotificationProbe.shared.received(response.actionIdentifier, chosen)
            return done()
        }
        let isTouched = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        Task {
            if let notice, let button {
                await received(button, typed, notice)
            } else if let notice, isTouched {
                await open(notice)
            }
            done()
        }
    }

    /// The app is open. It says nothing of the conversation that is on the screen.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content, conversation = Notice(category: content.categoryIdentifier, content.userInfo)?.conversation
        show(conversation != nil && conversation == AppModel.shared.router.shown ? [] : [.banner, .list, .sound])
    }
}

extension Router {
    /// The conversation on the screen.
    var shown: String? { tab == .discussions ? discussions.last?.id : nil }
}
