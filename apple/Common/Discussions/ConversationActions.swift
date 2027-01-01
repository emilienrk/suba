import SubaCore
import SubaUI
import SwiftUI

/// What a line of the list can do, in its menu, and the conversation itself in « Détails ».
struct ConversationMenu: View {
    let conversation: Conversation
    var isInList = true
    let act: (ConversationAction) -> Void
    @Environment(Client.self) private var client

    /// It is in no list, and follows its chief for the rest.
    private var isSubAgent: Bool { conversation.chief != nil }

    var body: some View {
        if !isSubAgent {
            Button(conversation.pinned ? "Désépingler" : "Épingler", systemImage: conversation.pinned ? "pin.slash" : "pin") {
                client.change([conversation.id], ConversationChanges(pinned: !conversation.pinned))
            }
            Button(conversation.locked ? "Retirer le verrou" : "Verrouiller", systemImage: conversation.locked ? "lock.open" : "lock") {
                client.toggleLock(of: conversation)
                if !conversation.locked { act(.putAway) }
            }
        }
        Button("Renommer", systemImage: "pencil") { act(.rename(conversation)) }
        if !isSubAgent {
            Button(conversation.archived ? "Désarchiver" : "Archiver", systemImage: conversation.archived ? "tray.and.arrow.up" : "archivebox") {
                client.change([conversation.id], ConversationChanges(archived: !conversation.archived))
                if !conversation.archived { act(.putAway) }
            }
        }
        if isInList {
            Button("Sélectionner", systemImage: "checkmark.circle") { act(.select(conversation)) }
            Divider()
        }
        Button("Supprimer", systemImage: "trash", role: .destructive) { act(.delete([conversation])) }.tint(.red)
    }
}

/// Goes with `renaming`, on a view that stays: a menu is gone before its alert.
struct RenameButton: View {
    /// Null before its first message.
    let conversation: Conversation?
    @Binding var renamed: Conversation?

    var body: some View {
        Button("Renommer", systemImage: "pencil") {
            closeKeyboard()
            renamed = conversation
        }
        .disabled(conversation == nil)
    }
}

/// « Confier à un autre agent ». Nothing when there is no other one.
struct HandOverMenu: View {
    /// Whose conversation it is.
    let agent: String
    let onChoice: (String) -> Void
    @Environment(Client.self) private var client

    var body: some View {
        let others = client.usualAgents.filter { $0.id != agent }
        if !others.isEmpty {
            Menu("Confier à un autre agent", systemImage: "person.2") {
                ForEach(others) { other in Button(other.name) { onChoice(other.id) } }
            }
        }
    }
}

/// What has to be asked first, or that belongs to the list.
enum ConversationAction {
    case rename(Conversation), select(Conversation), delete([Conversation])
    /// It was locked or archived: its own screen has nothing more to show.
    case putAway
}

extension Client {
    /// Whoever holds the iPhone can lock a conversation. Only its owner takes the lock off.
    func toggleLock(of conversation: Conversation) {
        Task {
            if conversation.locked {
                guard (try? await Owner.confirm(String(localized: "Retirer le verrou d’une discussion"))) == true else { return }
            }
            change([conversation.id], ConversationChanges(locked: !conversation.locked))
        }
    }
}

extension View {
    func renaming(_ conversation: Binding<Conversation?>) -> some View { modifier(Renaming(conversation: conversation)) }

    /// Asks first. `done` comes once they are deleted.
    func deleting(_ conversations: Binding<[Conversation]>, done: @escaping () -> Void = {}) -> some View {
        modifier(Deleting(conversations: conversations, done: done))
    }
}

private struct Renaming: ViewModifier {
    @Binding var conversation: Conversation?
    @Environment(Client.self) private var client
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .alert("Renommer", isPresented: Binding { conversation != nil } set: { if !$0 { conversation = nil } }, presenting: conversation) { conversation in
                TextField("Titre", text: $title)
                Button("Annuler", role: .cancel) {}
                Button("Renommer") { client.change([conversation.id], ConversationChanges(title: title)) }.disabled(title.trimmed.isEmpty)
            }
            .onChange(of: conversation?.id) { if let conversation { title = conversation.name } }
    }
}

private struct Deleting: ViewModifier {
    @Binding var conversations: [Conversation]
    let done: () -> Void
    @Environment(Client.self) private var client
    @State private var errand = Errand()

    func body(content: Content) -> some View {
        content
            .alert(question, isPresented: Binding { !conversations.isEmpty } set: { if !$0 { conversations = [] } }, presenting: conversations) { conversations in
                Button("Annuler", role: .cancel) {}
                Button("Supprimer", role: .destructive) {
                    errand.run {
                        try await client.delete(conversations.map(\.id))
                        Voice.shared.player.forget()
                        for conversation in conversations { Voice.shared.recorder.discard(leftIn: conversation.id) }
                        done()
                    }
                }
            } message: { conversations in
                Text(conversations.count == 1 ? "Ses messages et ses fichiers sont effacés du serveur et de tous tes appareils."
                    : "Leurs messages et leurs fichiers sont effacés du serveur et de tous tes appareils.")
            }
            .alert(errand)
    }

    private var question: LocalizedStringKey {
        conversations.count == 1 ? "Supprimer « \(conversations[0].name) » ?" : "Supprimer ces \(conversations.count) discussions ?"
    }
}

/// Its last question and answer, above the menu.
struct ConversationPeek: View {
    let row: ConversationRow
    @Environment(Client.self) private var client

    var body: some View {
        let messages = last
        VStack(alignment: .leading, spacing: 12) {
            Text(row.conversation.name).font(.headline).lineLimit(2)
            ForEach(messages) { message in
                if message.role == .user {
                    BubbleView(message.words).lineLimit(4).environment(\.contentWidth, 304)
                } else {
                    Text(verbatim: message.text.plain).lineLimit(12)
                }
            }
            if messages.isEmpty { Text(verbatim: row.conversation.preview.inUserWords.plain).foregroundStyle(Palette.muted) }
        }
        .foregroundStyle(Palette.text)
        .padding(18)
        .frame(width: 340, alignment: .leading)
        .background(Palette.background)
    }

    private var last: [Message] {
        let ids = (try? client.store.thread(row.id))?.messages.suffix(8).map(\.id) ?? []
        return ((try? client.store.messages(ids)) ?? []).filter { !$0.isHidden }.suffix(2).filter { !$0.text.isEmpty }
    }
}
