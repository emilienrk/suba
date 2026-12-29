import SubaCore
import SubaUI
import SwiftUI

/// Where the server is, whether it goes well, and its updates.
struct ServerPage: View {
    @Environment(Client.self) private var client
    @Environment(AppModel.self) private var app
    @State private var status: ServerStatus?
    @State private var checks = Remote<[ServerStatus.Check]>()
    @State private var isChecking = false
    @State private var errand = Errand()
    @State private var isAsking = false
    @State private var isUnreachable = false

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("Adresse", value: client.api.pairing.url.absoluteString)
                LabeledContent("Connexion") {
                    Text(client.isConnected ? "Connecté" : client.isOffline ? "Hors connexion" : "Connexion…")
                        .foregroundStyle(client.isConnected ? Palette.live : Palette.muted)
                }
                LabeledContent("Version", value: status?.version ?? "–")
            }
            UpdateSection(status: $status)
            diagnostic
            Section {
                Button("Délier \(ThisDevice.this)", role: .destructive) { isAsking = true }.foregroundStyle(Palette.danger)
                    .confirmationDialog("Délier \(ThisDevice.this) ?", isPresented: $isAsking, titleVisibility: .visible) {
                        Button("Délier", role: .destructive) { Task { await unpair() } }
                    } message: {
                        Text("Ce qui n’est pas encore parti sera perdu.")
                    }
            } footer: {
                Text("Tes discussions restent sur le serveur. Elles sont effacées de \(ThisDevice.this).").foregroundStyle(Palette.muted)
            }
            Section {
            } footer: {
                Text("Suba \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
            }
        }
        .navigationTitle("Serveur")
        .inlineTitle()
        .task(id: client.isConnected) { if let known = try? await client.api.status() { status = known } }
        .task(id: isChecking) {
            guard isChecking else { return }
            await checks.load { try await client.api.status(checks: true).checks ?? [] }
            if !Task.isCancelled { isChecking = false }
        }
        .alert(errand)
        .alert("Le serveur est injoignable", isPresented: $isUnreachable) {
            Button("Effacer quand même", role: .destructive) { Task { await app.unpair(.asked) } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Il garderait \(ThisDevice.this) parmi ses appareils : tu pourras l’y retirer plus tard, depuis un autre appareil.")
        }
    }

    // MARK: Its state

    private var diagnostic: some View {
        Section {
            Button { isChecking = true } label: {
                HStack {
                    Label("Lancer le diagnostic", systemImage: "stethoscope")
                    Spacer()
                    if isChecking { ProgressView() }
                }
            }
            .disabled(isChecking || client.isOffline)
            if let problem = checks.problem { Text(problem).foregroundStyle(Palette.danger) }
            ForEach(Array((checks.value ?? []).enumerated()), id: \.offset) { _, check in
                Label { Text(check.text).font(.subheadline).textSelection(.enabled) } icon: { check.level.mark }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("check")
            }
        } footer: {
            Text("Le même que `suba doctor`, dans ses mots.").foregroundStyle(Palette.muted)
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

extension ServerStatus.Check.Level {
    @ViewBuilder fileprivate var mark: some View {
        switch self {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.live).accessibilityLabel("Bon")
        case .problem: Image(systemName: "xmark.octagon.fill").foregroundStyle(Palette.danger).accessibilityLabel("Problème")
        case .warning, .unknown: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.muted).accessibilityLabel("À savoir")
        }
    }
}
