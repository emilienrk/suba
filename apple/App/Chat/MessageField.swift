import SubaUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Where a message is written. It grows with its text, then scrolls.
///
/// Not a `TextField`: when the clipboard has only a picture, its view answers that it cannot paste, and the keyboard then offers that
/// picture above its keys for nothing.
struct MessageField: UIViewRepresentable {
    @Binding var text: String
    let label: String
    /// The text is there without being drawn.
    let isClear: Bool
    /// Only told: to have the cursor, ask with `isAsking`.
    @Binding var isFocused: Bool
    /// The cursor is wanted, after the text.
    @Binding var isAsking: Bool
    /// Pictures and videos of the clipboard.
    let paste: ([NSItemProvider]) -> Void

    private static let lines: CGFloat = 6

    func makeUIView(context: Context) -> FieldView {
        let field = FieldView(usingTextLayoutManager: true)
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(Palette.text)
        field.tintColor = UIColor(Palette.link)
        field.backgroundColor = .clear
        field.textContainerInset = .zero
        field.textContainer.lineFragmentPadding = 0
        field.contentInsetAdjustmentBehavior = .never
        field.accessibilityIdentifier = "field"
        field.delegate = context.coordinator
        field.text = text
        if isAsking { field.focus() }  // as soon as it is on the screen: the task of `updateUIView` comes too late to keep the keyboard
        return field
    }

    func updateUIView(_ field: FieldView, context: Context) {
        context.coordinator.parent = self
        field.pastePictures = paste
        field.accessibilityLabel = label
        field.isClear = isClear
        // The delegate tells every change, even in the middle of a composition: a text that differs was put there by the app.
        if field.text != text {
            field.text = text
            field.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            if field.isFirstResponder { field.scrollRangeToVisible(field.selectedRange) }
        }
        guard isAsking else { return }
        Task {
            isAsking = false
            field.focus()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: FieldView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let font = field.font else { return nil }
        let asked = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(asked, (font.lineHeight + font.leading) * Self.lines).rounded(.up))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MessageField

        init(_ parent: MessageField) { self.parent = parent }

        func textViewDidChange(_ field: UITextView) { parent.text = field.text }
        func textViewDidBeginEditing(_ field: UITextView) { parent.isFocused = true }
        func textViewDidEndEditing(_ field: UITextView) { parent.isFocused = false }
    }

    final class FieldView: UITextView {
        var pastePictures: ([NSItemProvider]) -> Void = { _ in }
        var isClear = false {
            didSet { if isClear != oldValue { textColor = isClear ? .clear : UIColor(Palette.text) } }
        }
        /// Asked for before it was on the screen.
        private var isWanted = false

        /// Where the cursor already is, it stays.
        func focus() {
            isWanted = window == nil
            guard !isWanted, !isFirstResponder, becomeFirstResponder() else { return }
            selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, isWanted { focus() }
        }

        /// The cursor is scrolled to before the field grows, which would leave the first lines out and room under the last one.
        override func layoutSubviews() {
            super.layoutSubviews()
            let last = max(contentSize.height - bounds.height, 0)
            if contentOffset.y > last, !isTracking, !isDecelerating { contentOffset.y = last }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if super.canPerformAction(action, withSender: sender) { return true }
            return action == #selector(paste(_:)) && Self.hasPictures
        }

        /// Its text, when what was copied has one too.
        override func paste(_ sender: Any?) {
            if super.canPerformAction(#selector(paste(_:)), withSender: sender) { super.paste(sender) } else { pastePictures(UIPasteboard.general.itemProviders) }
        }

        /// Only the types: to read what was copied would make iOS ask the user.
        private static var hasPictures: Bool {
            UIPasteboard.general.types(forItemSet: nil)?.joined().contains { UTType($0).map { $0.conforms(to: .image) || $0.conforms(to: .movie) } == true } == true
        }
    }
}
