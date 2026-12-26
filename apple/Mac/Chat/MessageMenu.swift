import SubaCore
import SubaUI
import SwiftUI

/// The menu of a message, by a right click.
struct MessageMenu: View {
    let row: MessageRow
    let model: ChatModel
    /// A passage of it may be selected.
    let isSelecting: Bool

    var body: some View {
        if isSelecting { Button("Copier la sélection") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) } }
        if !row.message.text.isEmpty { Button("Copier", systemImage: "square.on.square") { Clipboard.copy(row.message.text) } }
        if !row.words.isEmpty { Button("Sélectionner le texte", systemImage: "text.cursor") { model.selecting = row } }
        if row.message.role == .agent, row.message.status == .done, !row.message.text.isEmpty {
            let isPlaying = model.playback(of: row.id)?.isPlaying == true
            Button(isPlaying ? "Mettre en pause" : "Écouter", systemImage: isPlaying ? "pause" : "speaker.wave.2") { model.listen(to: row) }
        }
        if !row.message.text.isEmpty { Button("Partager…", systemImage: "square.and.arrow.up") { Export.share([row.message.text]) } }
        Divider()
        if model.canBranch(from: row) {
            Button("Continuer dans une nouvelle discussion", systemImage: "arrow.triangle.branch") { model.branch(from: row) }
        }
        if !isUntouched, !row.message.isUnderWay, model.rewind(to: row) != nil {
            // Counted now: the menu may have been open for a while.
            Button("Revenir à ce message", systemImage: "arrow.uturn.backward") { model.rewinding = model.rewind(to: row) }
        }
        // The rest is erased by going back.
        if isUntouched, row.delivery == .received {
            Button("Supprimer", systemImage: "trash", role: .destructive) { model.delete(row) }
        }
    }

    /// No agent has had it.
    private var isUntouched: Bool {
        let message = row.message
        return message.role == .user && message.sender == nil && message.turn == nil && [.waiting, .queued, .stopped].contains(message.status)
    }
}
