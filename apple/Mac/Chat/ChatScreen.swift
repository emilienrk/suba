import SubaCore
import SubaUI
import SwiftUI

struct ChatScreen: View {
    let destination: Router.Chat

    var body: some View { Text(verbatim: destination.id) }
}
