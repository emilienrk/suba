import SubaCore
import SubaUI
import UserNotifications

/// Gives a notification the face of its agent, before it shows. When something is missing, it goes through as it came: the name
/// of the agent is its title.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        contentHandler(Self.improved(request.content))
    }

    private static func improved(_ content: UNNotificationContent) -> UNNotificationContent {
        guard let notice = Notice(category: content.categoryIdentifier, content.userInfo), let id = notice.agent,
              let mutable = content.mutableCopy() as? UNMutableNotificationContent else { return content }
        // What is asked of the iPhone, rather than that something is.
        if let phone = notice.phone { mutable.body = [phone.summary, phone.details].filter { !$0.isEmpty }.joined(separator: "\n") }
        guard let agent = SharedFolder.group?.snapshot()?.agents.first(where: { $0.id == id }) else { return mutable }
        return mutable.withFace(of: id, agent.avatar, in: notice.conversation)
    }
}
