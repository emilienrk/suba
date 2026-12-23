import SubaCore
import SubaUI
import SwiftUI

/// The scheduled tasks. Comes in A8: `client.tasks` has them already, always up to date.
struct TasksScreen: View {
    @Environment(Client.self) private var client

    var body: some View {
        NavigationStack {
            ContentUnavailableView("Aucune tâche", systemImage: "clock", description: Text(
                "Pour en créer une, demande-la dans une discussion : « tous les lundis à 9 h, liste mes rendez-vous »."))
                .background(Palette.background)
                .offlineBanner(client)
                .navigationTitle("Tâches")
                .toolbarTitleDisplayMode(.inlineLarge)
        }
    }
}
