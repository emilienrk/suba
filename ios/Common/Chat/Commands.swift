import SubaCore
import SubaUI
import SwiftUI

/// Those of the app, which the server does not know.
enum AppCommand: String, CaseIterable {
    case btw, new, stop

    var description: String {
        switch self {
        case .btw: String(localized: "Poser une question à part, sans déranger cette discussion")
        case .new: String(localized: "Commencer une autre discussion")
        case .stop: String(localized: "Arrêter l’agent")
        }
    }
}

extension Command {
    /// Those of the server have an English description. A skill has the one that its author gave it.
    fileprivate var inUserWords: Command {
        guard !skill else { return self }
        let description: String
        switch name {
        case "compact": description = String(localized: "Résumer la discussion, pour libérer la mémoire de l’agent")
        case "code-review": description = String(localized: "Relire les changements d’un projet, avant leur commit")
        case "security-review": description = String(localized: "Chercher des failles dans les changements d’un projet")
        case "goal": description = String(localized: "Travailler jusqu’à atteindre un objectif")
        case "boost": description = String(localized: "Réfléchir davantage à la demande")
        case "swarm": description = String(localized: "Partager le travail entre plusieurs agents")
        default: return self
        }
        return Command(name: name, description: description, skill: skill)
    }
}

extension ChatModel {
    /// What is typed after `/`, at the beginning of the field and until the first space. Null: this is not a command.
    var commandStart: String? {
        let text = draft.text
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return nil }
        return String(text.dropFirst())
    }

    private func canDo(_ command: AppCommand) -> Bool {
        switch command {
        case .btw: lastDone != nil
        case .new: true
        case .stop: working != nil
        }
    }

    func commands(startingWith start: String) -> [Command] {
        let own = AppCommand.allCases.filter(canDo).map { Command(name: $0.rawValue, description: $0.description, skill: false) }
        let names = Set(AppCommand.allCases.map(\.rawValue))
        let others = client.commands(backend: backend, agent: choice.agent).filter { !names.contains($0.name) }.map(\.inUserWords)
        return (own + others).filter { start.isEmpty || $0.name.lowercased().hasPrefix(start.lowercased()) }
    }

    func choose(_ command: Command) {
        switch AppCommand(rawValue: command.name) {
        case .new, .stop: run("/\(command.name)")
        default:
            draft.text = "/\(command.name) "
            isAsking = true
        }
    }

    /// False when the server has to have this text, as any other.
    @discardableResult
    func run(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let name = words.first, name.hasPrefix("/"), let command = AppCommand(rawValue: String(name.dropFirst())) else { return false }
        // The agent may have ended just before: it is not to be told to stop.
        guard canDo(command) || command == .stop else { return false }
        switch command {
        case .btw:
            guard words.count == 2 else { return true }  // the question is still to come
            askAside(String(words[1]))
        case .new where words.count == 1: startAnother()
        case .stop where words.count == 1:
            draft.text = ""
            if canDo(.stop) { stop() }
        default: return false
        }
        return true
    }
}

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
