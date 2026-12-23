import SubaCore
import SubaUI
import SwiftUI
import UserNotifications
import UserNotificationsUI

/// An unfolded question, or what is asked of the iPhone: the whole of it, and its own buttons.
///
/// Only a protocol comes from UserNotificationsUI, so the linker would drop it, and iOS would not find the class that hosts
/// this one: hence `-needed_framework` in the settings of the target.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content, notice = Notice(category: content.categoryIdentifier, content.userInfo)
        let agent = notice?.agent.flatMap { id in SharedFolder.group?.snapshot()?.agents.first { $0.id == id } }
        host.rootView = AnyView(AskedView(agent: content.title, conversation: content.subtitle, avatar: agent?.avatar,
                                          words: notice?.phone?.summary ?? content.body, details: notice?.phone?.details ?? ""))
        let room = host.sizeThatFits(in: CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude))
        preferredContentSize = CGSize(width: view.bounds.width, height: room.height)
        extensionContext?.notificationActions = buttons(notice, content.userInfo["options"] as? [String] ?? [])
    }

    private func buttons(_ notice: Notice?, _ options: [String]) -> [UNNotificationAction] {
        if let phone = notice?.phone {
            return phone.isDoneWithoutOpening ? [.make(.accept), .make(.refuse)] : [.make(.open)]
        }
        return options.enumerated().map { .make(.option($0), $1) } + [.make(.reply)]
    }
}

private struct AskedView: View {
    let agent: String
    let conversation: String
    let avatar: Agent.Avatar?
    let words: String
    let details: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AvatarView(avatar, size: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent).font(.callout.weight(.semibold))
                    if !conversation.isEmpty { Text(conversation).font(.footnote).foregroundStyle(Palette.muted) }
                }
                .lineLimit(1)
            }
            Text(words).font(.callout)
            if !details.isEmpty { Text(details).font(.subheadline).foregroundStyle(Palette.muted) }
        }
        .foregroundStyle(Palette.text)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}
