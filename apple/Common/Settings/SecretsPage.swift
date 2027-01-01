import SubaCore
import SubaUI
import SwiftUI

/// Their names and who gets them, never a value: the server does not give them back, and what is typed here only lives in
/// the field, until it is sent.
struct SecretsPage: View {
    @Environment(Client.self) private var client
    @State private var secrets = Remote<[SecretName]>()
    @State private var isAdding = false

    var body: some View {
        SettingsForm {
            RemoteRow(remote: secrets, retry: load)
            if let names = secrets.value {
                Section {
                    ForEach(names) { secret in
                        let kind = secret.kind ?? .variable
                        NavigationLink(value: SettingsPage.secret(secret.name, kind)) {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(secret.name).font(.callout.monospaced())
                                    Text("\(kind.title) · \(owners(secret.name))").font(.subheadline).foregroundStyle(Palette.muted)
                                }
                            } icon: { Image(systemName: kind.icon) }
                        }
                    }
                    if names.isEmpty { Text("Aucun secret pour l’instant").foregroundStyle(Palette.muted) }
                } footer: {
                    Text("Un agent avec un terminal peut lire les secrets auxquels il a accès. Accorde-les uniquement aux agents de confiance.").foregroundStyle(Palette.muted)
                }
                Section { Button("Ajouter un secret", systemImage: "plus") { isAdding = true } }
            }
        }
        .navigationTitle("Secrets")
        .inlineTitle()
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .sheet(isPresented: $isAdding) { NewSecretSheet(known: secrets.value?.map(\.name) ?? []) { await load() } }
    }

    private func load() async { await secrets.load(client.api.secrets) }

    private func owners(_ name: String) -> String {
        let owners = client.usualAgents.filter { $0.secrets.contains(name) }.map(\.name)
        return owners.isEmpty ? String(localized: "Aucun agent") : owners.formatted(.list(type: .and))
    }
}

/// One of them: who gets it, another value, or its end.
struct SecretPage: View {
    let name: String
    let kind: SecretKind
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var isReplaced = false
    @State private var isDeleting = false
    @State private var errand = Errand()

    var body: some View {
        SettingsForm {
            Section("Agents qui le reçoivent") {
                ForEach(client.usualAgents) { agent in
                    ServerToggle(isOn: agent.secrets.contains(name)) { try await give(to: agent.id, $0) } label: {
                        HStack(spacing: 12) { AvatarView(agent.avatar, size: 32); Text(agent.name) }
                    }
                }
            }
            Section {
                SecretInput(kind: kind, value: $value, submit: replace)
                Button("Remplacer la valeur", action: replace).disabled(value.isEmpty || errand.isRunning || client.isOffline)
            } header: {
                Label(kind.title, systemImage: kind.icon)
            } footer: {
                if isReplaced { Label("Remplacée", systemImage: "checkmark").foregroundStyle(Palette.live) } else {
                    Text("L’ancienne valeur ne peut pas être relue, ni ici ni ailleurs dans l’app.").foregroundStyle(Palette.muted)
                }
            }
            Section {
                Button("Supprimer ce secret", role: .destructive) { isDeleting = true }
                    .foregroundStyle(Palette.danger).disabled(client.isOffline)
                    .confirmationDialog("Supprimer \(name) ?", isPresented: $isDeleting, titleVisibility: .visible) {
                        Button("Supprimer", role: .destructive) {
                            errand.run {
                                try await client.api.deleteSecret(name)
                                dismiss()
                            }
                        }
                    } message: {
                        Text("Sa valeur est effacée du serveur. Ce qui s’en sert ne marchera plus.")
                    }
            }
        }
        .navigationTitle(name)
        .inlineTitle()
        .onDisappear { value = "" }
        .onChange(of: value) { if !value.isEmpty { isReplaced = false } }
        .alert(errand)
    }

    private func give(to agent: String, _ isGiven: Bool) async throws {
        var owners = Set(client.agents.filter { $0.secrets.contains(name) }.map(\.id))
        if isGiven { owners.insert(agent) } else { owners.remove(agent) }
        try await client.api.setSecret(name, agents: owners.sorted())
    }

    private func replace() {
        guard !value.isEmpty else { return }
        errand.run([.invalid: SecretRules.refusal]) {
            try await client.api.setSecret(name, value: value, kind: kind)
            (value, isReplaced) = ("", true)
        }
    }
}

private enum SecretRules {
    static var refusal: String { String(localized: "Vérifie le nom, le type et la taille du secret. Une variable tient sur une seule ligne.") }

    static func isName(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,63}/) != nil }
}

private struct NewSecretSheet: View {
    let known: [String]
    let onDone: () async -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = SecretKind.variable
    @State private var value = ""
    @State private var owners: Set<String> = []
    @State private var errand = Errand()

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    TextField("Nom", text: $name, prompt: Text(verbatim: "GITHUB_TOKEN")).font(.body.monospaced()).typing(.capitals)
                        .accessibilityIdentifier("name")
                    Picker("Type", selection: $kind) {
                        ForEach(SecretKind.allCases, id: \.self) { option in
                            Label(option.title, systemImage: option.icon).tag(option)
                        }
                    }
                    .onChange(of: kind) { value = "" }
                    SecretInput(kind: kind, value: $value)
                } footer: {
                    if !name.isEmpty, !SecretRules.isName(name) {
                        Text("Des lettres sans accent, des chiffres et « _ ».").foregroundStyle(Palette.danger)
                    } else if known.contains(name) {
                        Text("Ce nom existe déjà. Ouvre le secret pour le remplacer.").foregroundStyle(Palette.danger)
                    } else {
                        Text("Le serveur chiffre le secret. L’app ne conserve pas sa valeur.").foregroundStyle(Palette.muted)
                    }
                }
                Section("Agents qui le reçoivent") {
                    ForEach(client.usualAgents) { agent in
                        Toggle(isOn: Binding { owners.contains(agent.id) } set: { if $0 { owners.insert(agent.id) } else { owners.remove(agent.id) } }) {
                            HStack(spacing: 12) { AvatarView(agent.avatar, size: 32); Text(agent.name) }
                        }
                    }
                }
            }
            .navigationTitle("Nouveau secret")
            .inlineTitle()
            .saves(with: errand, isReady: SecretRules.isName(name) && !known.contains(name) && !value.isEmpty, save) { dismiss() }
        }
        .onDisappear { value = "" }
        .alert(errand)
    }

    private func save() {
        errand.run([.invalid: SecretRules.refusal]) {
            try await client.api.setSecret(name, value: value, kind: kind, agents: owners.sorted())
            value = ""
            await onDone()
            dismiss()
        }
    }
}
