import AppKit
import SubaUI
import SwiftUI

/// Where a message is written: Return sends it, Shift and Return goes to the next line. It grows with its text, then scrolls.
///
/// Not a `TextField`: it cannot tell a Return that ends a composition from one that sends, nor take a picture that is pasted.
struct MessageField: NSViewRepresentable {
    @Binding var text: String
    let label: String
    /// The cursor is wanted, after the text.
    @Binding var isAsking: Bool
    let actions: Actions

    struct Actions {
        var send: () -> Void
        /// Files or pictures of the clipboard. False when it has none.
        var paste: (NSPasteboard) -> Bool
        /// A key that the list of commands may want, or the messages that were sent: false when nobody does.
        var key: (Key) -> Bool
    }

    /// `older` and `newer` are up and down where the cursor has no other line to go to.
    enum Key { case up, down, tab, send, escape, older, newer }

    private static let lines: CGFloat = 12

    func makeNSView(context: Context) -> NSScrollView {
        let field = FieldView(usingTextLayoutManager: true)
        field.font = .preferredFont(forTextStyle: .body)
        field.textColor = NSColor(Palette.text)
        field.insertionPointColor = NSColor(Palette.text)
        field.drawsBackground = false
        field.isRichText = false
        field.allowsUndo = true
        field.isContinuousSpellCheckingEnabled = true
        // What is written may be code, or a command.
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isVerticallyResizable = true
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.autoresizingMask = [.width]
        field.delegate = context.coordinator
        context.coordinator.field = field
        field.setAccessibilityLabel(label)
        field.setAccessibilityIdentifier("field")
        field.string = text
        let scroll = NSScrollView()
        scroll.documentView = field
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let field = scroll.documentView as? FieldView else { return }
        field.actions = actions
        // Not in the middle of a composition: the text is not the user's last word yet.
        if field.string != text, !field.hasMarkedText() {
            field.string = text
            context.coordinator.undo.removeAllActions()  // they are about a text that is not there any more
            field.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            field.scrollRangeToVisible(field.selectedRange())
        }
        guard isAsking else { return }
        // At once if it can: a frame later, the line that was clicked in the sidebar would flash in the color of what has the keyboard.
        let isThere = field.window != nil
        if isThere { Self.focus(field) }
        Task {
            isAsking = false
            if !isThere { Self.focus(field) }
        }
    }

    private static func focus(_ field: FieldView) {
        field.window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let field = scroll.documentView as? FieldView, let font = field.font else { return nil }
        let line = NSLayoutManager().defaultLineHeight(for: font)
        let text = field.string.isEmpty ? " " : field.string + (field.string.hasSuffix("\n") ? " " : "")
        let asked = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        return CGSize(width: width, height: min(max(asked, line), line * Self.lines).rounded(.up))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageField
        /// Its own: that of the window would mix it with the other fields.
        let undo = UndoManager()

        weak var field: NSTextView?

        init(_ parent: MessageField) {
            self.parent = parent
            super.init()
            // The text view says nothing of these changes, and the former text would come back at the next drawing.
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(undone), name: name, object: undo)
            }
        }

        @objc private func undone() { if let field { parent.text = field.string } }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextView else { return }
            parent.text = field.string
        }

        /// As it is drawn: a long line is several.
        private func isOnLine(of place: Int, _ field: NSTextView) -> Bool {
            let cursor = field.selectedRange()
            guard cursor.length == 0 else { return false }
            func height(_ place: Int) -> CGFloat { field.firstRect(forCharacterRange: NSRange(location: place, length: 0), actualRange: nil).midY }
            return cursor.location == place || abs(height(cursor.location) - height(place)) < 1
        }

        func textView(_ field: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !field.hasMarkedText() else { return false }  // the keys belong to the composition
            switch command {
            case #selector(NSResponder.insertNewline):
                if (field as? FieldView)?.isNextLine == true {
                    field.insertNewlineIgnoringFieldEditor(nil)
                } else if !parent.actions.key(.send) {
                    parent.actions.send()
                }
                return true
            case #selector(NSResponder.moveUp): return parent.actions.key(.up) || isOnLine(of: 0, field) && parent.actions.key(.older)
            case #selector(NSResponder.moveDown):
                return parent.actions.key(.down) || isOnLine(of: (field.string as NSString).length, field) && parent.actions.key(.newer)
            case #selector(NSResponder.insertTab):
                if !parent.actions.key(.tab) { field.window?.selectNextKeyView(nil) }
                return true
            case #selector(NSResponder.insertBacktab):
                field.window?.selectPreviousKeyView(nil)
                return true
            case #selector(NSResponder.cancelOperation): return parent.actions.key(.escape)
            default: return false
            }
        }
    }

    final class FieldView: NSTextView {
        var actions: Actions?
        /// The key being pressed comes with Shift or Option.
        private(set) var isNextLine = false

        override func keyDown(with event: NSEvent) {
            isNextLine = !event.modifierFlags.isDisjoint(with: [.shift, .option])
            super.keyDown(with: event)
            isNextLine = false
        }

        override func paste(_ sender: Any?) {
            if actions?.paste(.general) != true { pasteAsPlainText(sender) }
        }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste), NSPasteboard.general.canReadObject(forClasses: [NSURL.self, NSImage.self]) { return isEditable }
            return super.validateUserInterfaceItem(item)
        }

        /// A file that is dropped here is for the whole conversation: only text is for the field.
        override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }
    }
}
