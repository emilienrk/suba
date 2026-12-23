import Observation
import SubaCore
import SwiftUI

/// Where the app is, and the only way to take it elsewhere: from a notification, a link, a shortcut or another screen.
@MainActor @Observable
final class Router {
    enum Tab: String, Hashable { case discussions, tasks, files, settings }

    /// A conversation, which may not exist yet.
    struct Chat: Hashable {
        var id: String
        /// Who will answer, in a new one.
        var agent: String?
        /// A message to go to.
        var message: String?
        var isIncognito = false
    }

    /// Words for the field of a conversation that is open, from one of its pages. Its screen puts them there, then forgets them.
    struct Proposal: Equatable {
        var conversation: String
        var text: String
    }

    var proposed: Proposal?
    var tab = Tab.discussions
    var discussions: [Chat] = []
    var settings: [SettingsPage] = []

    /// « Envoyer une photo », from out of the app: see `startsWithPhotos`.
    var isChoosingPhotos = false
    @ObservationIgnored var photoAgent: String?
    /// For the conversation that has just been opened with them: see `attachments(of:_:)`.
    @ObservationIgnored var coming: Attachments?

    /// The conversation that is about to show, with what was being written in the one that it replaces: see `ChatModel.turned`.
    @ObservationIgnored var turned: ChatModel?

    func open(conversation: String, at message: String? = nil) {
        tab = .discussions
        let chat = Chat(id: conversation, message: message)
        if discussions.last?.id != conversation || message != nil { discussions = [chat] }
    }

    func newConversation(with agent: String) {
        tab = .discussions
        discussions = [Chat(id: newID(), agent: agent)]
    }

    func open(_ page: SettingsPage) {
        tab = .settings
        settings = [page]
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
            if let page = first.flatMap(SettingsPage.init(link:)) { open(page) } else { (tab, settings) = (.settings, []) }
        default:
            guard let tab = Tab(rawValue: host) else { return false }
            self.tab = tab
        }
        return true
    }
}
