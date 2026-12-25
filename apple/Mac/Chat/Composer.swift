import SubaCore
import SubaUI
import SwiftUI

struct Composer: View {
    let model: ChatModel

    var body: some View {
        @Bindable var draft = model.draft
        TextField("Message", text: $draft.text, axis: .vertical)
            .textFieldStyle(.plain)
            .onSubmit { if model.send(draft.text) { draft.text = "" } }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .padding(12)
            .frame(maxWidth: RowList.widest + 24)
    }
}
