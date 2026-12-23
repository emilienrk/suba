import Foundation

extension Client {
    /// Its message has the id of the recording: if the app dies before the note is discarded and sends it again, it is still one
    /// message. `first` is who answers, in a conversation that does not exist yet: that of the note unless it changed.
    public func send(_ note: VoiceNote, first: Conversation.Choice? = nil) throws {
        var message = OutgoingMessage(id: note.file.id, text: "")
        if try store.thread(note.conversation).conversation == nil {
            let first = first ?? note.first
            // Not `agents`, which is still empty at launch.
            (message.agent, message.backend) = try (first?.agent ?? store.catalog().agents.first?.id, first?.backend)
            (message.model, message.effort) = (first?.model, first?.effort)
        }
        try send(message, with: [Attachment(file: note.file, url: note.url)], to: note.conversation)
    }
}
