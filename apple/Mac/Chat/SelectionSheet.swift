import SwiftUI

struct SelectionSheet: View {
    let text: String
    let quote: (String) -> Void

    var body: some View { ScrollView { Text(text).textSelection(.enabled).padding() } }
}
