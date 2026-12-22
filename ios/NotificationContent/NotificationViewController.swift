import UIKit
import UserNotifications
import UserNotificationsUI

/// An unfolded question: its options become the buttons of the notification.
///
/// Only a protocol comes from UserNotificationsUI, so the linker would drop it, and iOS would not find the class that hosts
/// this one: hence `-needed_framework` in the settings of the target.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private let label = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        label.font = .preferredFont(forTextStyle: .body)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        label.text = content.body
        let room = label.sizeThatFits(CGSize(width: view.bounds.width - 32, height: .greatestFiniteMagnitude))
        preferredContentSize = CGSize(width: view.bounds.width, height: room.height + 28)
        let options = content.userInfo["options"] as? [String] ?? []
        extensionContext?.notificationActions = options.map { UNNotificationAction(identifier: $0, title: $0) } + [
            UNTextInputNotificationAction(identifier: "reply", title: "Répondre", options: [], textInputButtonTitle: "Envoyer",
                                          textInputPlaceholder: "Message"),
        ]
    }
}
