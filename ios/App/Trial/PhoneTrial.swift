import SubaCore
import SubaUI
import SwiftUI

/// `-trial phone`: the cards of what the agents ask of this iPhone, with the real server and the real calendar, until the
/// conversations show them.
struct PhoneTrial: View {
    @State private var app = AppModel.shared
    @State private var asked: [String: AskedOfPhone] = [:]
    @State private var blocks: [Block] = []

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(blocks) { block in
                    MessageBlockView(block, isConnected: app.client?.isConnected == true, actions: actions(asked[block.id]!))
                }
            }
            .padding()
        }
        .background(Palette.background)
        .task {
            app.start()
            guard let client = app.client else { return }
            client.resume()
            do {
                for try await waiting in client.store.phoneRequests() {
                    for one in waiting { asked[one.id] = one }
                    show(client.store)
                }
            } catch {}
        }
        .task {
            app.start()
            guard let store = app.client?.store else { return }
            for await _ in store.changes() { show(store) }
        }
    }

    private func show(_ store: Store) {
        let messages = (try? store.messages(Array(Set(asked.values.map(\.message))))) ?? []
        blocks = messages.flatMap(\.blocks).filter { asked[$0.id] != nil }.reversed()  // a test wants its own first
    }

    private func actions(_ one: AskedOfPhone) -> BlockActions {
        BlockActions(
            drafts: BlockDrafts(), answer: { _ = try await app.client?.api.answer($0.id, $1) },
            perform: { block, _ in try await PhoneTool.perform(block, of: one.message, in: one.conversation) },
            picture: { _, _ in throw CancellationError() }, retry: { _ in }, discard: { _ in })
    }
}
