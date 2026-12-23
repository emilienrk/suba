import SwiftUI
import UIKit

/// `-trial rows`: the list alone, with a field in one of its rows and buttons for what only VoiceOver asks.
struct RowsTrial: View {
    @State private var controller = RowsController()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(String("Page plus haut")) { _ = controller.list.accessibilityScroll(.up) }
                Button(String("Page plus bas")) { _ = controller.list.accessibilityScroll(.down) }
            }
            .buttonStyle(.bordered)
            Wrapper(controller: controller)
        }
    }

    private struct Wrapper: UIViewControllerRepresentable {
        let controller: RowsController
        func makeUIViewController(context: Context) -> RowsController { controller }
        func updateUIViewController(_ controller: RowsController, context: Context) {}
    }
}

final class RowsController: UIViewController {
    let list = RowList()

    override func loadView() { view = list }

    override func viewDidLoad() {
        super.viewDidLoad()
        list.kind = { $0.message == "3" ? "field" : "text" }
        list.fill = { id, cell in
            cell.fill(UIHostingConfiguration {
                if id.message == "3" { FieldRow() } else { Text(verbatim: "Ligne \(id.message)").frame(height: 80) }
            })
        }
        list.set((0..<400).map { RowID(message: String($0), part: .bubble) })
    }
}

private struct FieldRow: View {
    @State private var text = ""

    var body: some View {
        TextField(String("Nom"), text: $text).textFieldStyle(.roundedBorder).frame(height: 80).accessibilityIdentifier("name")
    }
}
