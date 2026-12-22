import SubaCore
import UserNotifications

/// What the user does with a notification, by category. A4 fills it in, and asks for the permission.
@MainActor
final class Notifications: NSObject {
    static let shared = Notifications()

    /// The `aps.category` of `docs/api.md`.
    enum Category: String { case answer = "ANSWER", failure = "FAILURE", question = "QUESTION", phone = "PHONE", hidden = "HIDDEN" }

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            // Its buttons come from `NotificationContent`.
            UNNotificationCategory(identifier: Category.question.rawValue, actions: [], intentIdentifiers: [], options: []),
        ])
    }

    /// `action` is the button, or the system's own identifiers.
    private func received(action: String, typed: String?, category: Category?, conversation: String?) {
        guard action == UNNotificationDefaultActionIdentifier, let conversation else { return }
        AppModel.shared.router.open(conversation: conversation)
    }
}

extension Notifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content, action = response.actionIdentifier
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        guard content.userInfo["probe"] == nil else { return await NotificationProbe.shared.received(action, typed) }
        await received(action: action, typed: typed, category: Category(rawValue: content.categoryIdentifier),
                       conversation: content.userInfo["conversation"] as? String)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
