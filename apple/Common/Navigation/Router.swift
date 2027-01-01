import Observation
import SubaCore
import SwiftUI

/// Where the app is, and the only way to take it elsewhere: from a notification, a link, a shortcut or another screen.
@MainActor @Observable
final class Router {
    enum Tab: String, Hashable { case discussions, tasks, files, settings }

    /// A conversation, which may not exist yet. Or the list of the runs of a task: `id` is then the task's.
    struct Chat: Hashable {
        var id: String
        /// Who will answer, in a new one.
        var agent: String?
        /// A message to go to.
        var message: String?
        var isIncognito = false
        /// Of an incognito one with a neutral agent, which begins at once: the id of its first message. The others have it already.
        var begins: String?
        var isTask = false

        static func runs(of task: String) -> Self { Self(id: task, isTask: true) }
    }

    /// Words for the field of a conversation that is open, from one of its pages. Its screen puts them there, then forgets them.
    struct Proposal: Equatable {
        var conversation: String
        var text: String
    }

    var proposed: Proposal?
    var tab = Tab.discussions
    /// What is open in « Discussions ». A new conversation shows, even when it starts from one that is open in « Tâches ».
    var discussions: [Chat] = [] {
        didSet {
            guard let last = discussions.last, !oldValue.contains(last) else { return }
            tab = .discussions
            Self.close(last, in: &tasks)
        }
    }
    /// What is open in « Tâches ».
    var tasks: [Chat] = [] {
        didSet { if let last = tasks.last, !oldValue.contains(last) { Self.close(last, in: &discussions) } }
    }
    var settings: [SettingsPage] = []
    /// Where they have a window of their own, this opens it, and what is on the screen stays there.
    @ObservationIgnored var showsSettings: (() -> Void)?
    /// The conversation that this one works for. Going back from a sub-agent leads there, however it was opened.
    @ObservationIgnored var chief: (String) -> String? = { _ in nil }

    /// « Envoyer une photo », from out of the app: see `startsWithPhotos`.
    var isChoosingPhotos = false
    @ObservationIgnored var photoAgent: String?
    /// For the conversation that has just been opened with them: see `attachments(of:_:)`.
    @ObservationIgnored var coming: Attachments?

    /// The conversation that is about to show, with what was being written in the one that it replaces: see `ChatModel.turned`.
    @ObservationIgnored var turned: ChatModel?

    /// A conversation is open in one place: each field has a draft of its own, and the last to go would erase the other.
    private static func close(_ chat: Chat, in path: inout [Chat]) {
        if !chat.isTask { leave(chat.id, in: &path) }
    }

    /// The conversation on the screen.
    var shown: String? {
        let last = switch tab {
        case .discussions: discussions.last
        case .tasks: tasks.last
        case .files, .settings: Chat?.none
        }
        return last?.isTask == false ? last?.id : nil
    }

    /// Going back leads where the user was: « Tâches », the runs of a task, or else « Discussions ».
    func open(conversation: String, at message: String? = nil) {
        var path = tab == .tasks ? tasks : discussions
        if path.last?.id != conversation || message != nil {
            path = (tab == .tasks || tab == .discussions ? path.filter(\.isTask) : []) + way(to: Chat(id: conversation, message: message))
        }
        if tab == .tasks { tasks = path } else { (tab, discussions) = (.discussions, path) }
    }

    func way(to chat: Chat) -> [Chat] { (chief(chat.id).map { [Chat(id: $0)] } ?? []) + [chat] }

    /// In « Discussions », in place of what is open there.
    func show(_ chat: Chat) { discussions = way(to: chat) }

    /// Over its chief, which is on the screen.
    func open(subAgent: String) {
        if tab == .tasks { tasks.append(Chat(id: subAgent)) } else { discussions.append(Chat(id: subAgent)) }
    }

    /// Goes back from it, wherever it is open.
    func leave(_ conversation: String) {
        Self.leave(conversation, in: &discussions)
        Self.leave(conversation, in: &tasks)
    }

    /// What is open over it goes too.
    private static func leave(_ conversation: String, in path: inout [Chat]) {
        if let index = path.firstIndex(where: { !$0.isTask && $0.id == conversation }) { path.removeSubrange(index...) }
    }

    func newConversation(with agent: String) {
        tab = .discussions
        discussions = [Chat(id: newID(), agent: agent)]
    }

    /// The user chose this agent, and brings nothing: a neutral one begins at once.
    func startConversation(with agent: String, isIncognito: Bool = false, _ client: Client) {
        tab = .discussions
        discussions = [.starting(with: agent, isIncognito: isIncognito, client)]
    }

    func open(_ page: SettingsPage) { openSettings([page]) }

    private func openSettings(_ pages: [SettingsPage]) {
        if let showsSettings { showsSettings() } else { tab = .settings }
        settings = pages
    }

    /// `suba://conversation/<id>`, `suba://settings/<page>`, `suba://discussions`, `suba://tasks`, `suba://files`. The pairing
    /// is for `AppModel`. False when it is none of these.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard url.scheme == "suba", let host = url.host() else { return false }
        let first = url.pathComponents.dropFirst().first
        switch host {
        case "conversation":
            guard let first else { return false }
            open(conversation: first)
        case "settings":
            if let page = first.flatMap(SettingsPage.init(link:)) { open(page) } else { openSettings([]) }
        default:
            guard let tab = Tab(rawValue: host) else { return false }
            self.tab = tab
            if tab == .discussions { discussions = [] }  // the list, and not the conversation that the app opens on
        }
        return true
    }
}

extension Router.Chat {
    /// With the first message of a neutral agent. Another one waits for the user. If it cannot be written here, or sent from an incognito
    /// one, the server puts it before the first words of the user.
    @MainActor static func starting(with agent: String, isIncognito: Bool, _ client: Client) -> Self {
        var chat = Self(id: newID(), agent: agent, isIncognito: isIncognito)
        guard let agent = client.agent(agent), agent.isNeutral else { return chat }
        if isIncognito { chat.begins = newID() } else { try? client.send(OutgoingMessage(openingWith: agent), to: chat.id) }
        return chat
    }
}
