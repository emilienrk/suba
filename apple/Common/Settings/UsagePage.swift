import SubaCore
import SubaUI
import SwiftUI

/// The windows of each subscription, never added together, and what the engines need to work.
struct UsagePage: View {
    @Environment(Client.self) private var client
    @State private var usage = Remote<Usage>()
    @State private var backends = Remote<[Backend]>()
    @State private var isRefreshing = false
    @State private var login: Login?

    private struct Login: Identifiable { var id: String; var accounts: [String] }

    var body: some View {
        SettingsForm {
            RemoteRow(remote: usage, retry: load)
            if let usage = usage.value {
                Section { NavigationLink("Historique", value: SettingsPage.usageHistory).accessibilityIdentifier("history") } footer: { Text("Un bloc par abonnement, avec ses propres limites. Rien n’est additionné.").foregroundStyle(Palette.muted) }
                ForEach(usage.backends) { block($0) }
                if usage.backends.isEmpty { Text("Aucun moteur n’est installé sur le serveur.").foregroundStyle(Palette.muted) }
            }
            if let missing = backends.value?.filter({ !$0.installed }), !missing.isEmpty {
                Section("Pas installés") { ForEach(missing) { Text($0.label).foregroundStyle(Palette.muted) } }
            }
        }
        .navigationTitle("Quotas")
        .inlineTitle()
        .toolbar { if isRefreshing { ToolbarItem(placement: .trailing) { ProgressView().accessibilityLabel("Relevé en cours") } } }
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .task(id: client.isConnected) { await backends.load(client.api.backends) }
        // A key was added or removed on the page that this one leads to. On the Mac, coming back does not start the tasks again.
        .onChange(of: client.backends) {
            Task {
                await backends.load(client.api.backends)
                await load()
            }
        }
        .sheet(item: $login) { login in
            LoginSheet(backend: login.id, accounts: login.accounts) {
                Task {
                    await backends.load(client.api.backends)
                    await client.loadBackends(again: true)
                }
            }
        }
    }

    private func block(_ subscription: Usage.Subscription) -> some View {
        let backend = backends.value?.first { $0.name == subscription.name }
        return Section {
            ForEach(subscription.windows, id: \.label) { WindowRow(window: $0) }
            if subscription.windows.isEmpty {
                Text(subscription.at == nil ? "Pas encore de relevé" : "Aucune limite annoncée").foregroundStyle(Palette.muted)
            }
            state(of: backend)
            if backend?.providers == true {
                NavigationLink("Fournisseurs", value: SettingsPage.providers(subscription.name)).accessibilityIdentifier("providers \(subscription.name)")
            } else if subscription.name == "opencode", backend != nil, backend?.providers == nil {
                Text("Ton serveur est trop ancien pour gérer les clés.").foregroundStyle(Palette.muted)
            }
        } header: {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { title(subscription); Spacer(); date(subscription) }
                VStack(alignment: .leading, spacing: 2) { title(subscription); date(subscription) }
            }
        } footer: {
            if subscription.name == "claude" { Text("Claude ne dit son quota que pendant une réponse.").foregroundStyle(Palette.muted) }
        }
    }

    private func title(_ subscription: Usage.Subscription) -> some View {
        Text(subscription.label).font(.headline).foregroundStyle(Palette.text)
    }

    @ViewBuilder private func date(_ subscription: Usage.Subscription) -> some View {
        if let at = subscription.at { Text("relevé \(at.moment())").font(.subheadline).foregroundStyle(Palette.muted) }
    }

    @ViewBuilder private func state(of backend: Backend?) -> some View {
        switch backend?.problem {
        case .login:
            Label("Déconnecté", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.danger)
            Button("Reconnecter") { if let backend { login = Login(id: backend.name, accounts: backend.accounts) } }
                .accessibilityIdentifier("reconnect \(backend?.name ?? "")")
        case .outdated:
            VStack(alignment: .leading, spacing: 4) {
                Label("Trop ancien pour Suba", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.danger)
                if let detail = backend?.detail { Text("Ce que dit \(backend?.label ?? "") : \(detail)").font(.footnote).foregroundStyle(Palette.muted).textSelection(.enabled) }
            }
        case .some:
            LabeledContent("Connecté") { Text(backend?.version ?? "") }
        case nil:
            if backends.problem == nil { Text("Vérification de la connexion…").foregroundStyle(Palette.muted) }
        }
    }

    private func load() async {
        await usage.load(client.api.usage)
        isRefreshing = true
        defer { isRefreshing = false }
        await usage.refresh(client.api)
    }
}

extension Remote<Usage> {
    /// The server has answered with what it knew, and asks the CLIs, which take a few seconds.
    func refresh(_ api: API) async {
        for pause in [1, 2, 3, 5, 8] where value?.refreshing == true {
            guard (try? await Task.sleep(for: .seconds(pause))) != nil else { return }
            await load(api.usage)
        }
    }
}

struct WindowRow: View {
    let window: Usage.Window

    var body: some View {
        let used = window.isOver() ? 0 : window.used
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack { Text(window.name); Spacer(minLength: 12); detail }
                VStack(alignment: .leading, spacing: 2) { Text(window.name); detail }
            }
            GeometryReader { area in
                Capsule().fill(Palette.field).overlay(alignment: .leading) {
                    Capsule().fill(used > 85 ? Palette.danger : Palette.accent).frame(width: used > 0 ? max(8, area.size.width * min(used, 100) / 100) : 0)
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var detail: some View {
        let used = Text("\(Int(window.used.rounded())) % utilisés")
        return Group {
            if window.isOver() { Text("reparti \(window.resetsAt?.moment() ?? "")") } else if let date = window.resetsAt {
                Text("\(used), repart \(date.moment())")
            } else { used }
        }
        .font(.subheadline)
        .foregroundStyle(Palette.muted)
    }
}
