import SubaCore

extension Router {
    /// Puts words in the field of a conversation and goes there. Nothing is sent, and what the user was writing stays.
    ///
    /// The field of a conversation that is open is in memory: its screen takes `proposed` itself. Otherwise the draft is enough.
    func propose(_ text: String, in conversation: String, _ store: Store) {
        if discussions.last?.id == conversation {
            proposed = Proposal(conversation: conversation, text: text)
        } else {
            let draft = (try? store.draft(conversation)) ?? ""
            try? store.keep(draft: Self.adding(text, to: draft), of: conversation)
        }
        open(conversation: conversation)
    }

    /// The same words twice are there once: a form may be sent again.
    static func adding(_ text: String, to draft: String) -> String {
        if draft.isEmpty { return text }
        return draft == text || draft.hasSuffix("\n\(text)") ? draft : "\(draft)\n\(text)"
    }

    /// A new conversation where this file is already attached.
    func newConversation(with agent: String, about file: File, _ client: Client) {
        newConversation(with: agent)
        guard let conversation = discussions.last?.id else { return }
        try? client.attachmentDrafts(conversation).keep(.known(file))
    }
}
