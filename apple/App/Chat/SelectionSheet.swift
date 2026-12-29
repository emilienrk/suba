import SubaCore
import SubaUI
import SwiftUI

/// The words of a message, to choose a passage of: in the list, a long press stays in one paragraph.
struct SelectionSheet: View {
    let text: String
    let quote: (String) -> Void
    @State private var passage = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableText(text: text, passage: $passage, quote: take)
                .ignoresSafeArea(edges: .bottom)
                .background(Palette.background)
                .navigationTitle("Sélectionner le texte")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Citer") { take(passage) }.disabled(passage.trimmed.isEmpty)
                    }
                }
        }
    }

    private func take(_ passage: String) {
        quote(passage.asQuote)
        dismiss()
    }
}

extension String {
    /// The empty line keeps what is written next out of the quote.
    var asQuote: String {
        let lines = trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        return lines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n") + "\n\n"
    }
}

/// `Text` does not tell what is selected.
private struct SelectableText: UIViewRepresentable {
    let text: String
    @Binding var passage: String
    let quote: (String) -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.text = text
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = UIColor(Palette.text)
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 12, left: 14, bottom: 40, right: 14)
        view.accessibilityIdentifier = "selectable"
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        private let parent: SelectableText

        init(_ parent: SelectableText) { self.parent = parent }

        func textViewDidChangeSelection(_ view: UITextView) {
            parent.passage = (view.text as NSString).substring(with: view.selectedRange)
        }

        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let passage = (view.text as NSString).substring(with: range)
            guard !passage.trimmed.isEmpty else { return nil }
            return UIMenu(children: [UIAction(title: String(localized: "Citer")) { [parent] _ in parent.quote(passage) }] + suggestedActions)
        }
    }
}
