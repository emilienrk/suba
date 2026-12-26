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
        case .stop: working != nil || subAgents.contains(where: \.isAtWork)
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
