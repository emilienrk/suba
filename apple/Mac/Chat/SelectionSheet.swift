import AppKit
import SubaCore
import SubaUI
import SwiftUI

/// The words of a whole message, to choose a passage of: in the list, a selection stays in one paragraph.
struct SelectionSheet: View {
    let text: String
    let quote: (String) -> Void
    @State private var passage = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SelectableText(text: text, passage: $passage)
            .frame(minWidth: 460, idealWidth: 620, minHeight: 300, idealHeight: 460)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Citer", action: take).disabled(passage.trimmed.isEmpty) }
            }
    }

    private func take() {
        let lines = passage.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        // The empty line keeps what is written next out of the quote.
        quote(lines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n") + "\n\n")
        dismiss()
    }
}

/// `Text` does not say what is selected in it.
private struct SelectableText: NSViewRepresentable {
    let text: String
    @Binding var passage: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.string = text
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = NSColor(Palette.text)
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 16, height: 16)
        view.setAccessibilityIdentifier("selectable")
        view.delegate = context.coordinator
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator($passage) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let passage: Binding<String>

        init(_ passage: Binding<String>) { self.passage = passage }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            passage.wrappedValue = (view.string as NSString).substring(with: view.selectedRange())
        }
    }
}
