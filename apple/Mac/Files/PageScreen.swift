import SubaCore
import SwiftUI

struct PageScreen: View {
    let file: File
    let url: URL
    let onReply: (String) -> Void
    let onChange: () -> Void

    var body: some View { Text(verbatim: file.title) }
}

struct ShareSheet: View {
    let urls: [URL]

    var body: some View { ShareLink(items: urls).padding() }
}
