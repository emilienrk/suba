import SubaCore
import SubaUI
import SwiftUI

/// The menu bar. What is about a conversation is for the one that is open.
struct Menus: Commands {
    let app: AppModel
    let window: WindowState
    @FocusedValue(\.chat) private var chat
    @Environment(\.openWindow) private var openWindow

    private var router: Router { app.router }

    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .newItem) {
            Button("Nouvelle discussion", systemImage: "square.and.pencil") {
                if let client = app.client { inWindow { window.startConversation(client, router) } }
            }
            .keyboardShortcut("n")
            .disabled(app.client?.agents.isEmpty != false)
        }
        CommandGroup(after: .pasteboard) {
            Section {
                if router.tab == .files {
                    Button("Rechercher un fichier") { inWindow { window.look(in: .files) } }.keyboardShortcut("f").disabled(app.client == nil)
                } else {
                    Button("Rechercher dans la discussion") {
                        chat?.isSearching = true
                        window.wanted = .conversation
                    }
                    .keyboardShortcut("f")
                    .disabled(chat?.isEmpty != false || chat?.isIncognito == true)
                }
                Button("Rechercher partout", systemImage: "magnifyingglass") { inWindow { window.look(in: .everywhere) } }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(app.client == nil)
            }
        }
        CommandGroup(before: .sidebar) {
            Section {
                go("Discussions", "1") { router.tab = .discussions }
                go("À venir", "2") { router.go(to: .tasks(.upcoming)) }
                go("Récurrent", "3") { router.go(to: .tasks(.recurring)) }
                go("Fichiers", "4") { router.tab = .files }
            }
            Section { Button("Actualiser les fichiers") { window.refreshes += 1 }.keyboardShortcut("r").disabled(app.client == nil || router.tab != .files) }
        }
        CommandMenu("Discussion") {
            Button("Arrêter", systemImage: "stop") { chat?.stop() }.keyboardShortcut(".").disabled(chat?.working == nil)
            Divider()
            if let client = app.client, let chat, let conversation = chat.conversation, !chat.isIncognito {
                HandOverMenu(agent: chat.choice.agent) { chat.change(ConversationChanges(agent: $0)) }.environment(client)
                ConversationMenu(conversation: conversation, isInList: false) { window.act($0, on: conversation, router) }.environment(client)
            }
        }
        CommandGroup(replacing: .help) {}
    }

    private func go(_ name: LocalizedStringKey, _ key: KeyEquivalent, _ action: @escaping () -> Void) -> some View {
        Button(name) { inWindow(action) }.keyboardShortcut(key).disabled(app.client == nil)
    }

    private func inWindow(_ action: () -> Void) {
        openWindow(id: SubaMacApp.window)
        action()
    }
}
