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
            if let names = secrets.value?.map(\.name) {
                Section {
                    ForEach(names, id: \.self) { name in
                        NavigationLink(value: SettingsPage.secret(name)) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(name).font(.callout.monospaced())
                                Text(owners(name)).font(.subheadline).foregroundStyle(Palette.muted)
                            }
                        }
                    }
                    if names.isEmpty { Text("Aucun secret pour l’instant").foregroundStyle(Palette.muted) }
                } footer: {
                    Text("Rangés dans le `.env` du serveur. Les agents voient le nom, jamais la valeur, et chacun n’a que les siens.").foregroundStyle(Palette.muted)
                }
                Section { Button("Ajouter un secret", systemImage: "plus") { isAdding = true } }
            }
        }
        .navigationTitle("Secrets")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .sheet(isPresented: $isAdding) { NewSecretSheet(known: secrets.value?.map(\.name) ?? []) { await load() } }
    }

    private func load() async { await secrets.load(client.api.secrets) }

    private func owners(_ name: String) -> String {
        let owners = client.agents.filter { $0.secrets.contains(name) }.map(\.name)
        return owners.isEmpty ? String(localized: "Aucun agent") : owners.formatted(.list(type: .and))
    }
}

/// One of them: who gets it, another value, or its end.
struct SecretPage: View {
    let name: String
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var isReplaced = false
    @State private var isDeleting = false
    @State private var errand = Errand()

    var body: some View {
        SettingsForm {
            Section("Agents qui le reçoivent") {
                ForEach(client.agents) { agent in
                    ServerToggle(isOn: agent.secrets.contains(name)) { try await give(to: agent.id, $0) } label: {
                        HStack(spacing: 12) { AvatarView(agent.avatar, size: 32); Text(agent.name) }
                    }
                }
            }
            Section {
                SecureField("Nouvelle valeur", text: $value).onSubmit(replace).accessibilityIdentifier("value")
                Button("Remplacer la valeur", action: replace).disabled(value.isEmpty || errand.isRunning || client.isOffline)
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
        .navigationBarTitleDisplayMode(.inline)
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
            try await client.api.setSecret(name, value: value)
            (value, isReplaced) = ("", true)
        }
    }
}

private enum SecretRules {
    static var refusal: String { String(localized: "Le serveur refuse ce nom ou cette valeur. Une valeur tient sur une seule ligne.") }

    static func isName(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,63}/) != nil }
}

private struct NewSecretSheet: View {
    let known: [String]
    let onDone: () async -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var value = ""
    @State private var owners: Set<String> = []
    @State private var errand = Errand()

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    TextField("GITHUB_TOKEN", text: $name).font(.body.monospaced()).textInputAutocapitalization(.characters)
                        .autocorrectionDisabled().accessibilityIdentifier("name")
                    SecureField("Valeur", text: $value).accessibilityIdentifier("value")
                } footer: {
                    if !name.isEmpty, !SecretRules.isName(name) {
                        Text("Des lettres sans accent, des chiffres et « _ ».").foregroundStyle(Palette.danger)
                    } else if known.contains(name) {
                        Text("Ce secret existe déjà : sa valeur sera remplacée.").foregroundStyle(Palette.danger)
                    } else {
                        Text("La valeur va droit sur le serveur. Elle n’est ni gardée sur cet iPhone, ni affichée ensuite.").foregroundStyle(Palette.muted)
                    }
                }
                Section("Agents qui le reçoivent") {
                    ForEach(client.agents) { agent in
                        Toggle(isOn: Binding { owners.contains(agent.id) } set: { if $0 { owners.insert(agent.id) } else { owners.remove(agent.id) } }) {
                            HStack(spacing: 12) { AvatarView(agent.avatar, size: 32); Text(agent.name) }
                        }
                    }
                }
            }
            .navigationTitle("Nouveau secret")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if errand.isRunning { ProgressView() } else {
                        Button("Enregistrer", action: save).disabled(!SecretRules.isName(name) || value.isEmpty)
                    }
                }
            }
        }
        .onDisappear { value = "" }
        .alert(errand)
    }

    private func save() {
        errand.run([.invalid: SecretRules.refusal]) {
            // One that was there keeps the agents that had it.
            let others = client.agents.filter { $0.secrets.contains(name) }.map(\.id)
            try await client.api.setSecret(name, value: value, agents: owners.union(others).sorted())
            value = ""
            await onDone()
            dismiss()
        }
    }
}
