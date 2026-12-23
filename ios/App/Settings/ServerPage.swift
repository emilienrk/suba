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
    @State private var isUpdating = false
    @State private var isAskingToUpdate = false
    @State private var results: [ServerStatus.Update.Result] = []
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
            update
            diagnostic
            Section {
                Button("Délier cet iPhone", role: .destructive) { isAsking = true }.foregroundStyle(Palette.danger)
                    .confirmationDialog("Délier cet iPhone ?", isPresented: $isAsking, titleVisibility: .visible) {
                        Button("Délier", role: .destructive) { Task { await unpair() } }
                    } message: {
                        Text("Ce qui n’est pas encore parti sera perdu.")
                    }
            } footer: {
                Text("Tes discussions restent sur le serveur. Elles sont effacées de cet iPhone.").foregroundStyle(Palette.muted)
            }
            Section {
                NavigationLink("Micro depuis le bouton Action", value: SettingsPage.microphoneProbe)
                NavigationLink("Dictée en français", value: SettingsPage.dictationProbe)
                NavigationLink("Boutons d’une notification", value: SettingsPage.notificationProbe)
            } header: {
                Text("Sondes")
            } footer: {
                Text("Suba \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
            }
        }
        .navigationTitle("Serveur")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: client.isConnected) { await load() }
        .task(id: isUpdating) { await followUpdate() }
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
            Text("Il garderait cet iPhone parmi ses appareils : tu pourras l’y retirer plus tard, depuis un autre appareil.")
        }
    }

    // MARK: Its update

    private var update: some View {
        Section {
            Button { isAskingToUpdate = true } label: {
                HStack {
                    Label("Mettre à jour", systemImage: "arrow.down.circle")
                    Spacer()
                    if isUpdating { ProgressView() }
                }
            }
            .disabled(isUpdating || errand.isRunning || client.isOffline)
            .confirmationDialog("Mettre à jour le serveur ?", isPresented: $isAskingToUpdate, titleVisibility: .visible) {
                Button("Mettre à jour") {
                    errand.run {
                        try await client.api.update()
                        (results, isUpdating) = ([], true)
                    }
                }
            } message: {
                Text("Les moteurs d’abord, puis Suba, qui attend que tes agents aient fini avant de redémarrer.")
            }
            ForEach(results, id: \.name) { result in
                let name = result.name == "suba" ? "Suba" : Backend.name(result.name)
                VStack(alignment: .leading, spacing: 3) {
                    LabeledContent(name) {
                        Text(result.before == result.after ? result.after : "\(result.before) → \(result.after)").monospacedDigit()
                    }
                    if let problem = result.problem.words { Text(problem).font(.subheadline).foregroundStyle(Palette.danger) }
                    if !result.detail.isEmpty { Text("Ce que dit \(name) : \(result.detail)").font(.footnote).foregroundStyle(Palette.muted).textSelection(.enabled) }
                }
            }
        } footer: {
            Text(isUpdating ? "Quelques minutes. Tu peux quitter cette page." : "Tes moteurs et Suba. Chaque nouvelle version est essayée avec un vrai message.").foregroundStyle(Palette.muted)
        }
    }

    private func load() async {
        guard let known = try? await client.api.status() else { return }
        status = known
        if !known.update.results.isEmpty { results = known.update.results }
        if known.update.running { isUpdating = true }
    }

    /// Suba may start again at the end: what it said before stays on the screen.
    private func followUpdate() async {
        while isUpdating, (try? await Task.sleep(for: .seconds(2))) != nil {
            guard let known = try? await client.api.status() else { continue }
            status = known
            if !known.update.results.isEmpty { results = known.update.results }
            if !known.update.running { isUpdating = false }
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

extension ServerStatus.Update.Result.Problem {
    fileprivate var words: LocalizedStringKey? {
        switch self {
        case .none: nil
        case .outdated: "Trop ancien pour se mettre à jour seul"
        case .failed: "La mise à jour a échoué"
        case .silent: "Ne répond plus depuis la mise à jour"
        case .broken: "Répond mal depuis la mise à jour"
        case .unknown: "Un problème"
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
