import SubaCore
import SubaUI
import SwiftUI

/// What a conversation asks or shows over itself, in both apps.
struct ChatDialogs: ViewModifier {
    @Bindable var model: ChatModel
    @State private var hasQuoted = false

    func body(content: Content) -> some View {
        content
            .alert(model.errand, isElsewhere: model.isDetailed)
            .alert("Ce fichier n’est pas parti", isPresented: Binding { model.stuck != nil } set: { if !$0 { model.stuck = nil } }, presenting: model.stuck) { file in
                Button("Réessayer") { model.client.retryUploads() }
                Button("Supprimer le message", role: .destructive) { model.takeBack(file) }
                Button("Annuler", role: .cancel) {}
            } message: { file in
                Text("Son message attend « \(file.name) » pour partir.")
            }
            .alert("Revenir à ce message ?", isPresented: Binding { model.rewinding != nil } set: { if !$0 { model.rewinding = nil } }, presenting: model.rewinding) { rewind in
                Button("Annuler", role: .cancel) {}
                Button("Supprimer", role: .destructive) { model.goBack(rewind) }
            } message: { rewind in
                let erased = Text(rewind.gone.count == 1
                    ? "1 message est effacé du serveur et de tous tes appareils, avec ses fichiers. Rien ne permet de le retrouver."
                    : "\(rewind.gone.count) messages sont effacés du serveur et de tous tes appareils, avec leurs fichiers. Rien ne permet de les retrouver.")
                rewind.text.isEmpty ? erased : Text("\(erased) Le texte de ta question revient dans le champ.")
            }
            .sheet(item: $model.selecting, onDismiss: { (model.isAsking, hasQuoted) = (hasQuoted, false) }) { row in
                SelectionSheet(text: row.words) { quote in
                    model.propose(quote)
                    hasQuoted = true
                }
            }
            .sheet(isPresented: $model.isSearching) { ChatSearch(model: model) }
            .sheet(isPresented: $model.isDetailed) { DetailsSheet(model: model) }
            // Here and not in the row, which may leave the screen while the page of the CLI is open.
            .sheet(item: $model.reconnecting) { row in
                LoginSheet(backend: row.message.backend ?? model.backend) {
                    model.retry(row)
                    Task { await model.client.loadBackends(again: true) }
                }
            }
    }
}
