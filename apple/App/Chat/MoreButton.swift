import SubaUI
import SwiftUI

/// « … » under an answer: what a long press opens on the user's own messages. On an answer, it selects the text.
struct MoreButton: UIViewRepresentable {
    let row: MessageRow
    let model: ChatModel

    func makeUIView(context: Context) -> UIButton {
        let button = Button(type: .custom)
        button.setImage(UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: Touch.symbol)), for: .normal)
        button.tintColor = UIColor(Palette.muted)
        button.accessibilityLabel = String(localized: "Plus")
        button.accessibilityIdentifier = "more"
        button.isContextMenuInteractionEnabled = true
        button.showsMenuAsPrimaryAction = true
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        (button as? Button)?.content = { [row, model] in MessageMenu(row: row, model: model, controller: $0).menu }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: Touch.size, height: Touch.size)
    }

    /// Its menu is made when it opens: what can be done changes with the conversation.
    private final class Button: UIButton {
        var content: (UIViewController) -> UIMenu? = { _ in nil }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let controller = sequence(first: self as UIResponder, next: \.next).compactMap({ $0 as? UIViewController }).first,
                  let menu = content(controller) else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
        }
    }
}
