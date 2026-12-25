import SubaCore
import SubaUI
import SwiftUI

/// Above the field, while the name of a command is being typed.
struct CommandList: View {
    let model: ChatModel
    let start: String
    @State private var height: CGFloat = 0

    var body: some View {
        let found = model.commands(startingWith: start)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(found) { command in
                    Button { model.choose(command) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "/\(command.name)").font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                            if !command.description.isEmpty {
                                Text(verbatim: command.description).font(.footnote).foregroundStyle(Palette.muted).lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.horizontal, 16)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("command-\(command.name)")
                }
            }
            .padding(.vertical, 6)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, 236))
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .opacity(found.isEmpty ? 0 : 1)
        .task(id: [model.backend, model.choice.agent]) { await model.client.loadCommands(backend: model.backend, agent: model.choice.agent) }
    }
}
