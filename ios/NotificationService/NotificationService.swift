import SubaCore
import UserNotifications

/// Adds the avatar of the agent to a notification before it shows. Comes in A4: for now, it goes through as it came.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        contentHandler(request.content)
    }
}
