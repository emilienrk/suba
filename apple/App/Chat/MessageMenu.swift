import SubaCore
import SubaUI
import UIKit

/// The menu of a message: after a long press, or from the « … » of an answer. Each action is a function of this file: add it to `actions`.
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
    private var fromHere: [UIAction?] { [branch, goBack, edit, delete] }

    private var copy: UIAction? {
        guard !row.message.text.isEmpty else { return nil }
        return UIAction(title: String(localized: "Copier"), image: UIImage(systemName: "square.on.square")) { [row] _ in
            UIPasteboard.general.string = row.message.text
        }
    }

    private var select: UIAction? {
        guard !row.words.isEmpty else { return nil }
        return UIAction(title: String(localized: "Sélectionner le texte"), image: UIImage(systemName: "text.cursor")) { [row, model] _ in
            closeKeyboard()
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
        guard !row.message.isUntouched, !row.message.isUnderWay, model.rewind(to: row) != nil else { return nil }
        return UIAction(title: String(localized: "Revenir à ce message"), image: UIImage(systemName: "arrow.uturn.backward")) { [row, model] _ in
            closeKeyboard()
            model.rewinding = model.rewind(to: row)  // counted now: the menu may have been open for a while
        }
    }

    private var edit: UIAction? {
        guard model.canEdit(row) else { return nil }
        return UIAction(title: String(localized: "Modifier"), image: UIImage(systemName: "pencil")) { [row, model] _ in model.edit(row) }
    }

    /// The rest is erased by going back.
    private var delete: UIAction? {
        guard row.message.isUntouched, row.delivery == .received else { return nil }
        return UIAction(title: String(localized: "Supprimer"), image: UIImage(systemName: "trash"), attributes: .destructive) { [row, model] _ in
            model.delete(row)
        }
    }
}

extension MessageListController {
    /// « Citer », in the menu of a passage that is selected in an answer. SwiftUI gives neither this menu nor the passage: they come
    /// from the first responder.
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let passage = selectedPassage else { return }
        builder.insertChild(UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Citer")) { [model] _ in
                model.propose(passage.asQuote)
                model.isAsking = true
            },
        ]), atStartOfMenu: .root)
    }

    /// Not in the field of a card.
    private var selectedPassage: String? {
        guard let holder = list.passageHolder, let range = holder.selectedTextRange, let passage = holder.text(in: range), !passage.trimmed.isEmpty else { return nil }
        return passage
    }

    /// A passage may not take the focus from the field: iOS 27 would hide the keys and keep their place, even afterwards. The list comes
    /// down with the keyboard, and the next press selects.
    @objc func pressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, model.isWriting, let id = message(at: press.location(in: list)), model.row(id)?.hasActions == true else { return }
        closeKeyboard()
    }

    /// A tap elsewhere in the list lets go of the passage, but not one on its handles.
    @objc func tapped(_ tap: UITapGestureRecognizer) {
        guard let holder = list.passageHolder, !holder.bounds.insetBy(dx: -24, dy: -24).contains(tap.location(in: holder)) else { return }
        holder.resignFirstResponder()
    }
}

extension MessageListController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = message(at: location), let row = model.row(id), !row.hasActions else { return nil }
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
