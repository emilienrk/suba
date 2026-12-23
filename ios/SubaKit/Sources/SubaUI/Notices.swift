#if canImport(UIKit)  // the tests of the package run on the Mac
import Intents
import SubaCore
import SwiftUI
import UserNotifications

// What the notifications of the server and those of the app have in common.

extension UNNotificationAction {
    /// For the app and for its extension, which sets the buttons of a question. `words` are those of an option.
    public static func make(_ button: Notice.Button, _ words: String = "") -> UNNotificationAction {
        func action(_ title: String, _ symbol: String, _ options: UNNotificationActionOptions = []) -> UNNotificationAction {
            UNNotificationAction(identifier: button.id, title: title, options: options, icon: .init(systemImageName: symbol))
        }
        return switch button {
        case .reply:
            UNTextInputNotificationAction(
                identifier: button.id, title: String(localized: "Répondre", bundle: .module), options: [],
                icon: .init(systemImageName: "arrowshape.turn.up.left"),
                textInputButtonTitle: String(localized: "Envoyer", bundle: .module),
                textInputPlaceholder: String(localized: "Message", bundle: .module))
        case .read: action(String(localized: "Marquer comme lu", bundle: .module), "checkmark")
        case .retry: action(String(localized: "Relancer", bundle: .module), "arrow.clockwise")
        // It writes on the iPhone: not for whoever holds it while it is locked.
        case .accept: action(String(localized: "Ajouter", bundle: .module), "plus", .authenticationRequired)
        case .refuse: action(String(localized: "Non", bundle: .module), "xmark")
        case .open: action(String(localized: "Ouvrir", bundle: .module), "arrow.up.forward.app", .foreground)
        case .option: UNNotificationAction(identifier: button.id, title: words)
        }
    }
}

extension UNNotificationContent {
    /// The same, with the face of an agent in place of the icon of the app. The name of the agent is already its title. When iOS
    /// does not want it, it stays as it is.
    public func withFace(of agent: String, _ avatar: Agent.Avatar, in conversation: String) -> UNNotificationContent {
        let sender = INPerson(
            personHandle: INPersonHandle(value: agent, type: .unknown), nameComponents: nil, displayName: title,
            image: INImage(imageData: Self.face(avatar)), contactIdentifier: nil, customIdentifier: agent)
        let intent = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: body, speakableGroupName: nil,
            conversationIdentifier: conversation, serviceName: nil, sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate()
        return (try? updating(from: intent)) ?? self
    }

    /// Like `AvatarView`, which only the main actor can draw. iOS cuts the circle.
    private static func face(_ avatar: Agent.Avatar) -> Data {
        let symbol = avatar.symbol ?? "sparkle", color = avatar.color.flatMap(Color.init(hex:)) ?? Color(hex: "#2563c9")!
        let size = CGSize(width: 120, height: 120), configuration = UIImage.SymbolConfiguration(pointSize: 54, weight: .medium)
        return UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor(color).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            guard let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: (size.width - image.size.width) / 2, y: (size.height - image.size.height) / 2))
        }
    }
}
#endif
