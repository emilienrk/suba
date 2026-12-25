import SubaCore
import SwiftUI

struct PageScreen: View {
    let file: File
    let url: URL
    let onReply: (String) -> Void
    let onChange: () -> Void

    var body: some View { Text(verbatim: file.title) }
}
