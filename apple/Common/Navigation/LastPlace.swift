import SubaCore
import SwiftUI

/// The app opens where the user left it, and the first time on a new conversation with the default agent.
extension Router {
    /// `tasks`, or `discussions/<conversation>/<agent>`: what `Preferences.lastPlace` keeps. Null for a private conversation, of which
    /// nothing may stay on the device: the place before it is then the last one.
    var spot: String? {
        guard let last = (tab == .discussions ? discussions : tab == .tasks ? tasks : []).last, !last.isTask else { return tab.rawValue }
        return last.isIncognito ? nil : [tab.rawValue, last.id, last.agent ?? ""].joined(separator: "/")
    }

    /// Before anything is on the screen. A notification or a link leads elsewhere right after.
    func comeBack(_ client: Client) {
        guard isUntouched, let parts = UserDefaults.standard.string(forKey: Preferences.lastPlace)?.components(separatedBy: "/"),
              let tab = Tab(rawValue: parts[0]) else { return }
        if parts.count == 3 {
            // It may be gone, or never have begun: then only what was being written in it matters.
            let isThere = (try? client.store.conversation(parts[1])) != nil || (try? client.store.draft(parts[1]))?.isEmpty == false
            let chat = Chat(id: isThere ? parts[1] : newID(), agent: client.agent(parts[2])?.id)
            if tab == .tasks, isThere { tasks = way(to: chat) } else { show(chat) }
        }
        self.tab = tab
    }

    fileprivate func startFirst(_ agent: String?) {
        guard let agent, isUntouched, UserDefaults.standard.string(forKey: Preferences.lastPlace) == nil else { return }
        newConversation(with: agent)
    }

    private var isUntouched: Bool { tab == .discussions && discussions.isEmpty && tasks.isEmpty }
}

extension View {
    func keepsLastPlace(_ router: Router, _ client: Client) -> some View { modifier(LastPlace(router: router, client: client)) }
}

private struct LastPlace: ViewModifier {
    let router: Router
    let client: Client

    func body(content: Content) -> some View {
        content
            // The agents of a new server come after the first screen.
            .onChange(of: client.agents.first?.id, initial: true) { router.startFirst($1) }
            .onChange(of: router.spot) { if let spot = router.spot { UserDefaults.standard.set(spot, forKey: Preferences.lastPlace) } }
    }
}
