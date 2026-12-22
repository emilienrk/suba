import SubaCore
import SubaUI
import SwiftUI

/// The files of every conversation. Comes in A5, with `client.api.files`.
struct FilesScreen: View {
    @Environment(Client.self) private var client

    var body: some View {
        NavigationStack {
            ContentUnavailableView("Aucun fichier", systemImage: "folder", description: Text(
                "Ce que tu envoies et ce que tes agents préparent se retrouvera ici."))
                .background(Palette.background)
                .offlineBanner(client)
                .navigationTitle("Fichiers")
                .toolbarTitleDisplayMode(.inlineLarge)
        }
    }
}
