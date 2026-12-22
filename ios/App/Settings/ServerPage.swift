import SubaCore
import SubaUI
import SwiftUI

/// A8 adds the update and the diagnostic.
struct ServerPage: View {
    @Environment(Client.self) private var client
    @Environment(AppModel.self) private var app
    @State private var status: ServerStatus?
    @State private var isAsking = false
    @State private var isUnreachable = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Adresse", value: client.api.pairing.url.absoluteString)
                LabeledContent("Connexion") {
                    Text(client.isConnected ? "Connecté" : client.isOffline ? "Hors connexion" : "Connexion…")
                        .foregroundStyle(client.isConnected ? Palette.live : Palette.muted)
                }
                LabeledContent("Version", value: status?.version ?? "–")
            }
            Section {
                Button("Délier cet iPhone", role: .destructive) { isAsking = true }.foregroundStyle(Palette.danger)
            } footer: {
                Text("Tes discussions restent sur le serveur. Elles sont effacées de cet iPhone.")
            }
            Section {
                NavigationLink("Micro depuis le bouton Action", value: SettingsPage.microphoneProbe)
                NavigationLink("Dictée en français", value: SettingsPage.dictationProbe)
                NavigationLink("Boutons d’une notification", value: SettingsPage.notificationProbe)
            } header: {
                Text("Sondes")
            } footer: {
                Text("Suba \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
            }
        }
        .settingsStyle()
        .navigationTitle("Serveur")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: client.isConnected) { if let known = try? await client.api.status() { status = known } }
        .confirmationDialog("Délier cet iPhone ?", isPresented: $isAsking, titleVisibility: .visible) {
            Button("Délier", role: .destructive) { Task { await unpair() } }
        } message: {
            Text("Ce qui n’est pas encore parti sera perdu.")
        }
        .alert("Le serveur est injoignable", isPresented: $isUnreachable) {
            Button("Effacer quand même", role: .destructive) { Task { await app.unpair(.asked) } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Il garderait cet iPhone parmi ses appareils : tu pourras l’y retirer plus tard, depuis un autre appareil.")
        }
    }

    private func unpair() async {
        do {
            try await client.api.removeDevice(client.api.pairing.device)
            await app.unpair(.asked)
        } catch {
            isUnreachable = true
        }
    }
}
