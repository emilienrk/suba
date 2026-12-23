import SubaCore
import SubaUI
import UIKit

/// The menu of a message, after a long press. Each action is a function of this file: add it to `actions`.
@MainActor
struct MessageMenu {
    let row: MessageRow
    let model: ChatModel
    /// To present something, such as the share sheet.
    let controller: UIViewController

    var menu: UIMenu {
        UIMenu(children: [actions, fromHere].map { UIMenu(options: .displayInline, children: $0.compactMap(\.self)) }.filter { !$0.children.isEmpty })
    }

    private var actions: [UIAction?] { [copy, select, listen, share] }
    /// To take the conversation up again from this message.
    private var fromHere: [UIAction?] { [branch, goBack, delete] }

    private var copy: UIAction? {
        guard !row.message.text.isEmpty else { return nil }
        return UIAction(title: String(localized: "Copier"), image: UIImage(systemName: "square.on.square")) { [row] _ in
            UIPasteboard.general.string = row.message.text
        }
    }

    private var select: UIAction? {
        guard !row.words.isEmpty else { return nil }
        return UIAction(title: String(localized: "Sélectionner le texte"), image: UIImage(systemName: "text.cursor")) { [row, model] _ in
            UIApplication.shared.closeKeyboard()
            model.selecting = row
        }
    }

    private var listen: UIAction? {
        guard row.message.role == .agent, row.message.status == .done, !row.message.text.isEmpty else { return nil }
        let isPlaying = model.playback(of: row.id)?.isPlaying == true
        return UIAction(
            title: isPlaying ? String(localized: "Mettre en pause") : String(localized: "Écouter"),
            image: UIImage(systemName: isPlaying ? "pause" : "speaker.wave.2")
        ) { [row, model] _ in model.listen(to: row) }
    }

    private var share: UIAction? {
        guard !row.message.text.isEmpty else { return nil }
        return UIAction(title: String(localized: "Partager"), image: UIImage(systemName: "square.and.arrow.up")) { [row, controller] _ in
            controller.present(UIActivityViewController(activityItems: [row.message.text], applicationActivities: nil), animated: true)
        }
    }

    private var branch: UIAction? {
        guard model.canBranch(from: row) else { return nil }
        return UIAction(title: String(localized: "Continuer dans une nouvelle discussion"), image: UIImage(systemName: "arrow.triangle.branch")) { [row, model] _ in
            model.branch(from: row)
        }
    }

    private var goBack: UIAction? {
        guard !isUntouched, !row.message.isUnderWay, model.rewind(to: row) != nil else { return nil }
        return UIAction(title: String(localized: "Revenir à ce message"), image: UIImage(systemName: "arrow.uturn.backward")) { [row, model] _ in
            UIApplication.shared.closeKeyboard()
            model.rewinding = model.rewind(to: row)  // counted now: the menu may have been open for a while
        }
    }

    /// No agent has had it.
    private var isUntouched: Bool {
        let message = row.message
        return message.role == .user && message.turn == nil && [.waiting, .queued, .stopped].contains(message.status)
    }

    /// The rest is erased by going back.
    private var delete: UIAction? {
        guard isUntouched, row.delivery == .received else { return nil }
        return UIAction(title: String(localized: "Supprimer"), image: UIImage(systemName: "trash"), attributes: .destructive) { [row, model] _ in
            model.delete(row)
        }
    }
}

extension MessageListController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = message(at: location), let row = model.row(id) else { return nil }
        let menu = MessageMenu(row: row, model: model, controller: self).menu
        guard !menu.children.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { _ in menu }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        preview(of: configuration)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        preview(of: configuration)
    }

    /// All the rows of the message that are on screen, as one picture: a long answer is made of many.
    private func preview(of configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let id = configuration.identifier as? String else { return nil }
        let cells = visibleCells(of: id).map { ($0, $0.convert($0.bounds, to: view)) }
        let shown = cells.reduce(CGRect.null) { $0.union($1.1) }.intersection(readingArea)
        guard !shown.isEmpty else { return nil }
        let picture = UIView(frame: CGRect(origin: .zero, size: shown.size))
        picture.clipsToBounds = true
        picture.backgroundColor = UIColor(Palette.background)  // or what is under it would show through
        picture.layer.cornerRadius = 14
        for (cell, frame) in cells {
            guard let part = cell.snapshotView(afterScreenUpdates: false) else { continue }
            part.frame = frame.offsetBy(dx: -shown.minX, dy: -shown.minY)
            picture.addSubview(part)
        }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = UIColor(Palette.background)
        // Not in the list: it is upside down, and the picture would be too.
        let target = UIPreviewTarget(container: view, center: CGPoint(x: shown.midX, y: shown.midY))
        return UITargetedPreview(view: picture, parameters: parameters, target: target)
    }
}
