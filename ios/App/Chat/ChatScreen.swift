import SubaUI
import SwiftUI

struct ChatScreen: View {
    let conversation: TrialConversation

    var body: some View {
        MessageList(conversation: conversation)
            .ignoresSafeArea()
            .navigationTitle(conversation.title)
            .navigationSubtitle("Assistant · Claude Opus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    AvatarView(symbol: "sparkle", color: Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xC9 / 255))
                }
                .sharedBackgroundVisibility(.hidden)
            }
    }
}

private struct MessageList: UIViewControllerRepresentable {
    let conversation: TrialConversation

    func makeUIViewController(context: Context) -> MessageListController {
        MessageListController(conversation: conversation)
    }

    func updateUIViewController(_ controller: MessageListController, context: Context) {}

    static func dismantleUIViewController(_ controller: MessageListController, coordinator: ()) {
        controller.close()
    }
}
