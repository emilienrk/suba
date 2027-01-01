import SubaCore
import SubaUI
import SwiftUI

/// The keys and the accounts that an engine works with, such as opencode. It keeps them on the server, which never gives a key back.
struct ProvidersPage: View {
    let backend: String
    /// A new key serves.
    var onKey: () -> Void = {}
    @Environment(Client.self) private var client
    @State private var providers = Remote<Providers>()
    @State private var sheet: Sheet?
    @State private var notice: Notice?

    private enum Sheet: Identifiable {
        case new(Providers)
        case change(Providers.Connection, Providers)

        var id: String {
            switch self {
            case .new: "new"
            case .change(let connection, _): connection.id
            }
        }
    }

    enum Notice { case saved, formerStays }

    private var name: String { Backend.name(backend) }

    var body: some View {
        SettingsForm {
            RemoteRow(remote: providers, retry: load)
            if let found = providers.value {
                Section {
                    ForEach(found.connected, id: \.self) { connection in
                        if connection.kind == .key || connection.kind == .account {
                            Button { sheet = .change(connection, found) } label: {
                                HStack {
                                    row(connection, in: found)
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(client.isOffline)
                        } else { row(connection, in: found) }
                    }
                    if found.connected.isEmpty { Text("Aucun fournisseur connecté").foregroundStyle(Palette.muted) }
                } header: {
                    Text("Connectés")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        switch notice {
                        case .saved: Label("Clé enregistrée. Elle sera vérifiée à la première réponse.", systemImage: "checkmark").foregroundStyle(Palette.live)
                        case .formerStays:
                            Label("La nouvelle clé sert, mais l’ancienne n’a pas pu être retirée : elle est encore dans la liste.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Palette.danger)
                        case nil: EmptyView()
                        }
                        Text("Une clé est facturée par son fournisseur, à part de tes abonnements. Elle sert à tous tes agents qui utilisent \(name).")
                            .foregroundStyle(Palette.muted)
                    }
                }
                Section { Button("Ajouter une clé", systemImage: "plus") { sheet = .new(found) }.disabled(client.isOffline) }
            }
        }
        .navigationTitle("Fournisseurs")
        .inlineTitle()
        .refreshable { await load() }
        .task(id: client.isConnected) { await load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .new(let found): NewKeySheet(backend: backend, providers: found, onDone: changed)
            case .change(let connection, let found): ConnectionSheet(backend: backend, connection: connection, providers: found, onDone: changed)
            }
        }
    }

    private func row(_ connection: Providers.Connection, in found: Providers) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(connection.name)
            Text(found.isAlone(connection) ? connection.what : "\(connection.what) · \(connection.active ? String(localized: "utilisé") : String(localized: "en réserve"))")
                .font(.subheadline).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        await providers.load({ try await client.api.providers(of: backend) }, saying: [
            .notFound: String(localized: "\(name) n’est pas installé sur le serveur."),
            .unavailable: String(localized: "\(name) n’a pas répondu. S’il est ancien, mets-le à jour."),
        ])
    }

    /// Null: nothing was added, or it is not known.
    private func changed(_ notice: Notice?) {
        self.notice = notice
        Task {
            await load()
            await client.loadBackends(again: true)
        }
        if notice == .saved { onKey() }
    }
}

extension Providers.Connection {
    fileprivate var what: String {
        switch kind {
        case .key: String(localized: "Clé API")
        case .account: label.isEmpty || label == name ? String(localized: "Compte") : String(localized: "Compte \(label)")
        case .server, .unknown: String(localized: "Réglé sur le serveur")
        }
    }
}

private func refusals(_ engine: String) -> [APIError.Code: String] {
    [
        .invalid: String(localized: "Vérifie la clé, et ce que le fournisseur demande avec elle."),
        .notFound: String(localized: "\(engine) ne connaît plus ce fournisseur."),
        .unavailable: String(localized: "\(engine) n’a pas répondu. Regarde la liste avant de recommencer : le changement est peut-être fait."),
    ]
}

/// Which provider, then its key.
private struct NewKeySheet: View {
    let backend: String
    let providers: Providers
    let onDone: (ProvidersPage.Notice?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            SettingsForm {
                let found = providers.search(search)
                ForEach(found) { choice in
                    NavigationLink(value: choice) {
                        HStack {
                            Text(choice.name)
                            if let alias = choice.alias { Text(alias).foregroundStyle(Palette.muted) }
                        }
                    }
                }
                if found.isEmpty { Text("Aucun fournisseur de ce nom").foregroundStyle(Palette.muted) }
            }
            .searchable(text: $search, placement: .underTitle, prompt: "Chercher un fournisseur")
            .typing(.name)
            .navigationTitle("Quel fournisseur ?")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
            .navigationDestination(for: Providers.Choice.self) { choice in
                NewKeyPage(backend: backend, choice: choice, providers: providers) {
                    onDone($0)
                    if $0 != nil { dismiss() }
                }
            }
        }
    }
}

private struct NewKeyPage: View {
    let backend: String
    let choice: Providers.Choice
    let providers: Providers
    let onDone: (ProvidersPage.Notice?) -> Void
    @Environment(Client.self) private var client
    @State private var key = ""
    @State private var answers: [String: String] = [:]
    @State private var isAsking = false
    @State private var errand = Errand()

    var body: some View {
        SettingsForm {
            KeyFields(choice: choice, key: $key, answers: $answers, submit: submit)
            Section {
                Button("Ajouter la clé", action: submit).disabled(!choice.accepts(key, answers) || errand.isRunning || client.isOffline)
                    .confirmationDialog("La clé passera avant ton compte", isPresented: $isAsking, titleVisibility: .visible) {
                        Button("Ajouter la clé", action: save)
                    } message: {
                        Text("Ton compte \(choice.name) reste connecté, mais c’est la clé qui servira, et chaque réponse sera facturée. Retire-la pour revenir au compte.")
                    }
            } footer: {
                if providers.hasKey(choice.id) {
                    Text("Ce fournisseur a déjà une clé. La nouvelle passera avant ; pour la remplacer, touche plutôt l’ancienne dans la liste.").foregroundStyle(Palette.muted)
                }
            }
        }
        .navigationTitle(choice.name)
        .inlineTitle()
        .onDisappear { key = "" }
        .alert(errand)
    }

    private func submit() {
        guard choice.accepts(key, answers) else { return }
        if providers.accountServes(choice.id) { isAsking = true } else { save() }
    }

    private func save() {
        errand.run(refusals(Backend.name(backend))) {
            do {
                try await client.api.addKey(key, to: choice.id, of: backend, answers: answers)
                key = ""
                onDone(.saved)
            } catch {
                onDone(nil)
                throw error
            }
        }
    }
}

/// The key, and what has to come with it.
private struct KeyFields: View {
    let choice: Providers.Choice?
    @Binding var key: String
    @Binding var answers: [String: String]
    let submit: () -> Void

    var body: some View {
        Section {
            // In the words of the provider.
            ForEach(choice?.fields ?? []) { field in
                TextField(field.title, text: Binding { answers[field.key] ?? "" } set: { answers[field.key] = $0 }, prompt: Text(verbatim: field.placeholder.isEmpty ? field.title : field.placeholder))
                    .typing(.address).accessibilityIdentifier(field.key)
            }
            SecretInput(kind: .variable, value: $key, submit: submit)
        } footer: {
            Text("La clé va droit au serveur. L’app ne la conserve pas, et personne ne peut la relire ici.").foregroundStyle(Palette.muted)
        }
    }
}

/// Another key in its place, or its end. An account can only go.
private struct ConnectionSheet: View {
    let backend: String
    let connection: Providers.Connection
    let providers: Providers
    let onDone: (ProvidersPage.Notice?) -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var answers: [String: String] = [:]
    @State private var isRemoving = false
    @State private var errand = Errand()

    private var isKey: Bool { connection.kind == .key }
    private var choice: Providers.Choice? { providers.available.first { $0.id == connection.provider } }
    private var isReady: Bool { choice?.accepts(key, answers) == true && !errand.isRunning && !client.isOffline }

    var body: some View {
        NavigationStack {
            SettingsForm {
                if isKey, choice != nil {
                    KeyFields(choice: choice, key: $key, answers: $answers, submit: replace)
                    Section { Button("Remplacer la clé", action: replace).disabled(!isReady) } footer: {
                        if !connection.active { Text("La nouvelle clé passera avant ce qui sert en ce moment, et sera facturée.").foregroundStyle(Palette.muted) }
                    }
                } else {
                    Section { Text(connection.what) }
                }
                Section {
                    Button(isKey ? "Retirer la clé" : "Déconnecter le compte", role: .destructive) { isRemoving = true }
                        .foregroundStyle(Palette.danger).disabled(client.isOffline || errand.isRunning)
                        .confirmationDialog(isKey ? "Retirer la clé de \(connection.name) ?" : "Déconnecter le compte \(connection.name) ?", isPresented: $isRemoving, titleVisibility: .visible) {
                            Button(isKey ? "Retirer" : "Déconnecter", role: .destructive, action: remove)
                        } message: { Text(consequence) }
                }
            }
            .navigationTitle(connection.name)
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer", systemImage: "xmark") { dismiss() } } }
        }
        .onDisappear { key = "" }
        .alert(errand)
    }

    private var consequence: LocalizedStringKey {
        guard connection.active else { return "Ce n’est pas ce qui sert en ce moment : rien ne change pour tes agents." }
        return switch providers.next(after: connection)?.kind {
        case .key: "Une autre clé de ce fournisseur prendra sa place, et chaque réponse sera facturée."
        case .account: "Ton compte prendra sa place."
        default: "Les agents qui utilisent ses modèles ne pourront plus répondre."
        }
    }

    private func replace() {
        guard isReady else { return }
        work { try await client.api.addKey(key, to: connection.provider, of: backend, answers: answers, replacing: connection.id) ? .saved : .formerStays }
    }

    private func remove() {
        work {
            try await client.api.disconnect(connection.id, from: backend)
            return nil
        }
    }

    private func work(_ change: @escaping @MainActor () async throws -> ProvidersPage.Notice?) {
        errand.run(refusals(Backend.name(backend))) {
            do {
                let notice = try await change()
                key = ""
                onDone(notice)
                dismiss()
            } catch {
                onDone(nil)
                throw error
            }
        }
    }
}
