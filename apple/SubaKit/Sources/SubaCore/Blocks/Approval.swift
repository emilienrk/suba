import Foundation

/// The words of a card that asks for an approval. The server says what would be done: nothing of it may be left out here.
extension Block.Approval {
    /// A change, line by line. What was there and what comes are told apart by the card.
    public struct Line: Equatable, Sendable {
        /// Empty for a fact: the heading says enough.
        public var label: String
        public var removed: [String]
        public var added: [String]
        /// Texts, each on lines of its own.
        public var isText: Bool
    }

    /// `text` is the one of the block, for an action that this version does not know.
    public func heading(_ text: String) -> String {
        switch action {
        case .deleteConversations: conversations.count == 1 ? String(localized: "Supprimer une discussion", bundle: .module)
            : String(localized: "Supprimer \(conversations.count) discussions", bundle: .module)
        case .write: String(localized: "Écrire dans «\u{A0}\(name.inUserWords)\u{A0}»", bundle: .module)
        case .open: String(localized: "Ouvrir une discussion avec \(name)", bundle: .module)
        case .stop: String(localized: "Arrêter le travail dans «\u{A0}\(name.inUserWords)\u{A0}»", bundle: .module)
        case .resume: String(localized: "Relancer la réponse de «\u{A0}\(name.inUserWords)\u{A0}»", bundle: .module)
        case .createAgent: String(localized: "Créer l’agent \(name)", bundle: .module)
        case .changeAgent: String(localized: "Modifier l’agent \(name)", bundle: .module)
        case .deleteAgent: String(localized: "Supprimer l’agent \(name)", bundle: .module)
        case .changeMemory where deletes: String(localized: "Retirer un fait de la mémoire", bundle: .module)
        case .changeMemory where isAddition: String(localized: "Ajouter un fait à la mémoire", bundle: .module)
        case .changeMemory: String(localized: "Changer un fait de la mémoire", bundle: .module)
        case .undoMemory: String(localized: "Revenir sur un changement de la mémoire", bundle: .module)
        case .addServer: String(localized: "Ajouter le serveur MCP \(name)", bundle: .module)
        case .removeServer: String(localized: "Supprimer le serveur MCP \(name)", bundle: .module)
        case .deleteSecret: String(localized: "Supprimer le secret \(name)", bundle: .module)
        case .changeSettings: String(localized: "Changer les réglages du serveur", bundle: .module)
        case .update: String(localized: "Mettre à jour les moteurs et le serveur", bundle: .module)
        case .unknown: text.split(separator: "\n").first.map(String.init) ?? ""
        }
    }

    /// What it leads to, under the heading. Empty when the heading says it all.
    public var consequence: String {
        switch action {
        case .deleteConversations: String(localized: "Messages et fichiers sont effacés pour de bon.", bundle: .module)
        case .deleteAgent:
            String(localized: "Ses consignes et sa mémoire sont effacées. Ses discussions et ses tâches passent à \(heir).", bundle: .module)
        case .deleteSecret: String(localized: "Ce qui s’en sert ne marchera plus.", bundle: .module)
        case .addServer where value(of: "command") != nil:
            String(localized: "Cette commande tournera sur ton serveur, avec tous tes droits.", bundle: .module)
        case .addServer: String(localized: "Les agents enverront à cette adresse ce qu’ils lui demandent.", bundle: .module)
        case .changeMemory, .undoMemory:
            switch name {
            case "USER.md": String(localized: "Mémoire générale, «\u{A0}Toi\u{A0}»", bundle: .module)
            case "MEMORY.md": String(localized: "Mémoire générale, «\u{A0}Le reste\u{A0}»", bundle: .module)
            case "OWN_MEMORY.md": String(localized: "Sa propre mémoire", bundle: .module)
            default: name
            }
        case .update: String(localized: "Une fois les agents au repos, le serveur peut redémarrer.", bundle: .module)
        default: ""
        }
    }

    /// The words of the button that says yes.
    public var verb: String {
        switch action {
        case _ where deletes: String(localized: "Supprimer", bundle: .module)
        case .write, .open: String(localized: "Envoyer", bundle: .module)
        case .stop: String(localized: "Arrêter", bundle: .module)
        case .resume: String(localized: "Relancer", bundle: .module)
        case .createAgent: String(localized: "Créer", bundle: .module)
        case .addServer: String(localized: "Ajouter", bundle: .module)
        case .changeMemory where isAddition: String(localized: "Ajouter", bundle: .module)
        case .changeAgent, .changeMemory, .changeSettings: String(localized: "Modifier", bundle: .module)
        case .undoMemory: String(localized: "Rétablir", bundle: .module)
        case .update: String(localized: "Mettre à jour", bundle: .module)
        default: String(localized: "Autoriser", bundle: .module)
        }
    }

    /// How it ended, once it is closed.
    public func outcome(_ state: JSON) -> (words: String, isProblem: Bool) {
        switch (BlockAnswer(state: state), state["problem"]?.string) {
        case (.approved, "changed"?): (String(localized: "Rien n’a été fait : ça a changé entre-temps.", bundle: .module), true)
        case (.approved, _?): (String(localized: "Ça n’a pas marché.", bundle: .module), true)
        case (.approved, nil) where state["done"]?.bool == true:
            (deletes ? String(localized: "Supprimé.", bundle: .module) : String(localized: "Fait.", bundle: .module), false)
        case (.approved, nil): (String(localized: "En cours…", bundle: .module), false)
        case (.refused, _): (String(localized: "Tu as refusé.", bundle: .module), false)
        default: (String(localized: "Sans réponse : rien n’a été fait.", bundle: .module), false)
        }
    }

    /// Of an agent that would be made.
    public var avatar: Agent.Avatar? {
        guard action == .createAgent else { return nil }
        return .init(symbol: value(of: "symbol")?.string, color: value(of: "color")?.string)
    }

    /// Nothing is replaced.
    private var isAddition: Bool { changes.allSatisfy { ($0.before ?? .null) == .null } }

    private var heir: String { value(of: "heir")?.string ?? "" }

    private func value(of field: String) -> JSON? { changes.first { $0.field == field }?.after }

    /// All that changes, but what the card already says in another way.
    public var lines: [Line] {
        changes.compactMap { change in
            switch (action, change.field) {
            case (.deleteAgent, "heir"), (.createAgent, "symbol"), (.createAgent, "color"): return nil
            default: break
            }
            var before = values(change.before, of: change.field), after = values(change.after, of: change.field)
            if change.before?.array != nil, change.after?.array != nil {  // two lists are told by what they do not share
                (before, after) = (before.filter { !after.contains($0) }, after.filter { !before.contains($0) })
            } else if change.after?.array?.isEmpty == true {
                after = [String(localized: "Aucun", bundle: .module)]
            }
            return Line(label: Self.label(change.field), removed: before, added: after, isText: Self.texts.contains(change.field))
        }
    }

    private static let texts = ["instructions", "text", "fact", "url", "command", "env", "headers"]

    private func values(_ value: JSON?, of field: String) -> [String] {
        switch value {
        case nil, .null: isNothingAValue ? Self.nothing(field).map { [$0] } ?? [] : []
        case .array(let items): items.compactMap(\.string).map { Self.word($0, of: field) }
        case .string(let text): text.isEmpty ? [] : [Self.word(text, of: field)]
        case .number(let number): [Self.number(Int(number), of: field)]
        case .bool(let bool): [bool ? String(localized: "Oui", bundle: .module) : String(localized: "Non", bundle: .module)]
        case .object: []
        }
    }

    /// Something that was there before has another value: its default one. What is made has no former value.
    private var isNothingAValue: Bool { action == .changeAgent || action == .changeSettings }

    private static func nothing(_ field: String) -> String? {
        switch field {
        case "model", "effort", "voice", "symbol", "color": String(localized: "Par défaut", bundle: .module)
        case "folder": String(localized: "Aucun", bundle: .module)
        case "archive_after_days": String(localized: "Jamais", bundle: .module)
        default: nil
        }
    }

    private static func label(_ field: String) -> String {
        switch field {
        case "fact": ""
        case "name": String(localized: "Nom", bundle: .module)
        case "description": String(localized: "À quoi il sert", bundle: .module)
        case "instructions": String(localized: "Consignes", bundle: .module)
        case "backend": String(localized: "Moteur", bundle: .module)
        case "model": String(localized: "Modèle", bundle: .module)
        case "effort": String(localized: "Effort", bundle: .module)
        case "folder": String(localized: "Dossier", bundle: .module)
        case "voice": String(localized: "Voix", bundle: .module)
        case "rights": String(localized: "Droits", bundle: .module)
        case "secrets": String(localized: "Secrets", bundle: .module)
        case "mcp_servers": String(localized: "Serveurs MCP", bundle: .module)
        case "skills": String(localized: "Skills", bundle: .module)
        case "symbol": String(localized: "Avatar", bundle: .module)
        case "color": String(localized: "Couleur", bundle: .module)
        case "position": String(localized: "Place dans la liste", bundle: .module)
        case "to": String(localized: "Pour", bundle: .module)
        case "text": String(localized: "Message", bundle: .module)
        case "agents": String(localized: "Agents", bundle: .module)
        case "url": String(localized: "Adresse", bundle: .module)
        case "command": String(localized: "Commande", bundle: .module)
        case "env": String(localized: "Variables", bundle: .module)
        case "headers": String(localized: "En-têtes", bundle: .module)
        case "backends": String(localized: "Moteurs", bundle: .module)
        case "version": String(localized: "Version", bundle: .module)
        case "archive_after_days": String(localized: "Archiver sans activité", bundle: .module)
        default: field
        }
    }

    private static func word(_ text: String, of field: String) -> String {
        switch field {
        case "backend", "backends": Backend.name(text)
        case "model": Backend.Model(id: text, label: Backend.modelName(text)).fullName
        case "effort": Backend.effortName(text)
        case "voice": ServerVoice.shortName(of: text)
        case "mcp_servers" where text == "all", "skills" where text == "all": String(localized: "Tous", bundle: .module)
        case "rights": Right(rawValue: text).map(name) ?? text
        default: text
        }
    }

    private static func number(_ number: Int, of field: String) -> String {
        switch field {
        case "position": String(number + 1)  // the server counts from 0
        case "archive_after_days": number == 1 ? String(localized: "Après 1 jour", bundle: .module)
            : String(localized: "Après \(number) jours", bundle: .module)
        default: String(number)
        }
    }

    private static func name(_ right: Right) -> String {
        switch right {
        case .terminal: String(localized: "Terminal et fichiers", bundle: .module)
        case .web: String(localized: "Web", bundle: .module)
        case .memory: String(localized: "Lire ma mémoire", bundle: .module)
        case .memoryWrite: String(localized: "Modifier ma mémoire", bundle: .module)
        case .ownMemory: String(localized: "Sa propre mémoire", bundle: .module)
        case .phone: String(localized: "Mon iPhone", bundle: .module)
        case .autonomous: String(localized: "Agir sans me demander", bundle: .module)
        case .delegate: String(localized: "Lancer des sous-agents", bundle: .module)
        }
    }
}

extension Block.Approval.Subject {
    /// Its title, as the user reads it.
    public var words: String { title.inUserWords }

    /// « 12 messages, hier »: an agent may have changed the title, not this.
    public var size: String {
        let day = DateWords().day(activeAt)
        return messages == 1 ? String(localized: "1 message, \(day)", bundle: .module) : String(localized: "\(messages) messages, \(day)", bundle: .module)
    }
}
