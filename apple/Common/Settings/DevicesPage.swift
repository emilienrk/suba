import SubaCore
import SubaUI
import SwiftUI

struct DevicesPage: View {
    @Environment(Client.self) private var client
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var leaving: Device?
    @State private var isAdding = false
    @State private var hasFailed = false

    var body: some View {
        SettingsForm {
            Section {
                ForEach(client.devices.sorted { rank($0) < rank($1) }) { device in
                    let isThisOne = device.id == client.api.pairing.device
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                    layout {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isThisOne ? ThisDevice.this.capitalizedFirst : device.name)
                            Text("Relié le \(device.createdAt, format: .dateTime.day().month(.wide).year())")
                                .font(.subheadline)
                                .foregroundStyle(Palette.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if isThisOne {
                            Text(client.isConnected ? "Connecté" : "Hors connexion").foregroundStyle(client.isConnected ? Palette.live : Palette.muted)
                        } else {
                            Button("Retirer", role: .destructive) { leaving = device }
                                .buttonStyle(.borderless)
                                .foregroundStyle(client.isOffline ? Palette.muted : Palette.danger)
                                .disabled(client.isOffline)
                                .accessibilityLabel("Retirer \(device.name)")
                                .accessibilityIdentifier("remove-\(device.name)")
                        }
                    }
                }
            } footer: {
                Text("Chaque appareil a sa propre clé. Retirer un appareil lui coupe l’accès tout de suite. \(ThisDevice.this.capitalizedFirst) se délie dans Réglages, Serveur.").foregroundStyle(Palette.muted)
            }
            Section {
                DisclosureGroup("Ajouter un appareil", isExpanded: $isAdding) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("1. Sur le serveur, tape `suba pair`. Un QR code s’affiche, valable 5 minutes et une seule fois.")
                        Text("2. Sur l’autre appareil, ouvre Suba et scanne-le.")
                    }
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("Le code ne se crée que sur le serveur : personne ne peut ajouter un appareil depuis un iPhone volé.").foregroundStyle(Palette.muted)
            }
        }
        .navigationTitle("Appareils")
        .inlineTitle()
        .confirmationDialog(
            "Retirer « \(leaving?.name ?? "") » ?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } },
            titleVisibility: .visible, presenting: leaving
        ) { device in
            Button("Retirer", role: .destructive) { Task { await remove(device) } }
        } message: { _ in
            Text("Il perd l’accès tout de suite, et ses données s’effacent à sa prochaine connexion. Pour revenir, il faudra le relier à nouveau.")
        }
        .alert("Pas retiré", isPresented: $hasFailed) {} message: {
            Text("Le serveur est injoignable. Cet appareil a toujours accès : réessaie quand tu auras une connexion.")
        }
    }

    /// This one first, then the latest.
    private func rank(_ device: Device) -> TimeInterval {
        device.id == client.api.pairing.device ? -.infinity : -device.createdAt.timeIntervalSince1970
    }

    private func remove(_ device: Device) async {
        do {
            try await client.api.removeDevice(device.id)
        } catch let error as APIError where error.code == .notFound {  // it was removed from elsewhere
        } catch {
            hasFailed = true
        }
    }
}
