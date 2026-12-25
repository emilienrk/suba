import Observation
import SubaCore
import SwiftUI

/// What the menus of the app, which are outside of the window, ask of it.
@MainActor @Observable
final class WindowState {
    static let shared = WindowState()

    enum Field { case everywhere, files, conversation }

    var columns = NavigationSplitViewVisibility.automatic
    /// Which conversations the sidebar shows.
    var filter = ConversationFilter.all
    /// Which tasks « Tâches » shows: each kind has its line in the sidebar.
    var tasks = TasksScreen.Kind.upcoming
    /// What is looked for in every conversation.
    var query = ""
    /// The search field where the cursor goes. It takes it, then forgets this.
    var wanted: Field?
    /// The arrows go from one conversation to the next: the cursor stays in the sidebar.
    @ObservationIgnored var isBrowsing = false
    /// « Parler à qui ? »
    var isChoosing = false
    var renamed: Conversation?
    /// They wait for a yes.
    var deleted: [Conversation] = [] {
        didSet { if !deleted.isEmpty { leaving = deleted.map(\.id) } }
    }
    @ObservationIgnored private var leaving: [String] = []
    /// The files are asked for again each time that it changes.
    var refreshes = 0

    func look(in field: Field) {
        if field == .everywhere { columns = .all }
        wanted = field
    }

    func startConversation(_ client: Client, _ router: Router) {
        if client.agents.count > 1 {
            columns = .all  // the button that it hangs from is there
            isChoosing = true
        } else if let agent = client.agents.first {
            router.newConversation(with: agent.id)
        }
    }

    func act(_ action: ConversationAction, on conversation: Conversation, _ router: Router) {
        switch action {
        case .rename(let conversation): renamed = conversation
        case .delete(let conversations): deleted = conversations
        case .putAway: router.leave(conversation.id)
        case .select: break
        }
    }

    func leaveDeleted(_ router: Router) { for conversation in leaving { router.leave(conversation) } }
}

/// A line of the sidebar.
enum Place: Hashable {
    case tasks(TasksScreen.Kind), files
    case chat(Router.Chat)
}

extension Router {
    /// Where the user is, as a line of the sidebar has it: for one run of a task, that of the task.
    var place: Place? {
        switch tab {
        case .tasks: .tasks(WindowState.shared.tasks)
        case .files: .files
        case .discussions, .settings: discussions.first.map { .chat(Chat(id: $0.id, message: $0.message, isTask: $0.isTask)) }
        }
    }

    func go(to place: Place) {
        switch place {
        case .tasks(let kind):
            if WindowState.shared.tasks != kind { (WindowState.shared.tasks, tasks) = (kind, []) }
            tab = .tasks
        case .files: tab = .files
        case .chat(let chat):
            // It may be open already, behind another tab: its field is left alone.
            if discussions.count != 1 || discussions[0].id != chat.id || chat.message != nil { discussions = [chat] }
            tab = .discussions
        }
    }
}
