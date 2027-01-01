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
        case address(Providers.Added?)

        var id: String {
            switch self {
            case .new: "new"
            case .change(let connection, _): connection.id
            case .address(let added): added?.id ?? "address"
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
                            opening(.change(connection, found)) { row(connection.name, detail(connection, in: found)) }
                        } else { row(connection.name, detail(connection, in: found)) }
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
                if !found.added.isEmpty {
                    Section("À ton adresse") {
                        ForEach(found.added) { added in
                            opening(.address(added)) {
                                row(added.name, "\(added.url) · \(added.models.count == 1 ? String(localized: "1 modèle") : String(localized: "\(added.models.count) modèles"))")
                            }
                        }
                    }
                }
                Section {
                    Button("Ajouter une clé", systemImage: "plus") { sheet = .new(found) }
                    Button("Ajouter une adresse", systemImage: "network") { sheet = .address(nil) }
                } footer: {
                    Text("Une adresse est celle d’un service compatible avec l’API d’OpenAI, comme Ollama ou LM Studio sur une de tes machines.").foregroundStyle(Palette.muted)
                }
                .disabled(client.isOffline)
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
            case .address(let added): AddressSheet(backend: backend, added: added, onDone: changed)
            }
        }
    }

    private func opening(_ next: Sheet, @ViewBuilder _ row: () -> some View) -> some View {
        Button { sheet = next } label: {
            HStack {
                row()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .disabled(client.isOffline)
    }

    private func detail(_ connection: Providers.Connection, in found: Providers) -> String {
        found.isAlone(connection) ? connection.what : "\(connection.what) · \(connection.active ? String(localized: "utilisé") : String(localized: "en réserve"))"
    }

    private func row(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
            Text(detail).font(.subheadline).foregroundStyle(Palette.muted)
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

/// A provider with an address of its own: a new one, or what changes in one.
private struct AddressSheet: View {
    let backend: String
    let added: Providers.Added?
    let onDone: (ProvidersPage.Notice?) -> Void
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var url: String
    @State private var models: String
    @State private var key = ""
    @State private var isRemoving = false
    @State private var errand = Errand()

    init(backend: String, added: Providers.Added?, onDone: @escaping (ProvidersPage.Notice?) -> Void) {
        (self.backend, self.added, self.onDone) = (backend, added, onDone)
        _name = State(initialValue: added?.name ?? "")
        _url = State(initialValue: added?.url ?? "")
        _models = State(initialValue: added?.models.joined(separator: "\n") ?? "")
    }

    private var engine: String { Backend.name(backend) }
    private var isReady: Bool { [name, url].allSatisfy { $0.contains { !$0.isWhitespace } } && !client.isOffline }

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    TextField("Nom", text: $name, prompt: Text(verbatim: "Ollama")).typing(.name).accessibilityIdentifier("name")
                    TextField("Adresse", text: $url, prompt: Text(verbatim: "http://192.168.1.10:11434/v1")).typing(.address).accessibilityIdentifier("url")
                    .disabled(added?.hasKey == true)
                } footer: {
                    if added?.hasKey == true {
                        Text("La clé est faite pour cette adresse. Pour en changer, retire ce fournisseur et ajoute-le de nouveau.").foregroundStyle(Palette.muted)
                    } else if Providers.isExposed(url) {
                        Label("Cette adresse n’est pas chiffrée, et n’est pas sur ton réseau : la clé et tes discussions y passeraient en clair.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Palette.danger)
                    }
                }
                Section { SecretInput(kind: .variable, value: $key) } header: { Text("Clé API") } footer: {
                    Text(added?.hasKey == true ? "Laisse vide pour garder la clé actuelle." : "Facultative : Ollama et LM Studio n’en demandent pas.").foregroundStyle(Palette.muted)
                }
                Section {
                    TextEditor(text: $models).font(.callout.monospaced()).frame(minHeight: 96, maxHeight: 200).typing(.name)
                        .writingToolsBehavior(.disabled).accessibilityLabel("Modèles").accessibilityIdentifier("models")
                } header: {
                    Text("Modèles")
                } footer: {
                    Text(added?.hasKey == true ? "Un par ligne. Pour relire la liste à cette adresse, vide ce champ et retape la clé." : "Un par ligne. Laisse vide pour lire la liste à cette adresse.")
                        .foregroundStyle(Palette.muted)
                }
                if let added {
                    Section {
                        Button("Retirer ce fournisseur", role: .destructive) { isRemoving = true }
                            .foregroundStyle(Palette.danger).disabled(client.isOffline || errand.isRunning)
                            .confirmationDialog("Retirer \(added.name) ?", isPresented: $isRemoving, titleVisibility: .visible) {
                                Button("Retirer", role: .destructive) { remove(added) }
                            } message: {
                                Text(added.hasKey ? "Sa clé est effacée aussi. Les agents qui utilisent ses modèles ne pourront plus répondre." : "Les agents qui utilisent ses modèles ne pourront plus répondre.")
                            }
                    }
                }
            }
            .navigationTitle(added?.name ?? String(localized: "Nouvelle adresse"))
            .inlineTitle()
            .saves(with: errand, isReady: isReady, save) { dismiss() }
        }
        .onDisappear { key = "" }
        .alert(errand)
    }

    private func save() {
        let hasKey = key.contains { !$0.isWhitespace }, models = models.split(whereSeparator: \.isWhitespace).map(String.init)
        errand.run([
            .invalid: String(localized: "Vérifie le nom, l’adresse, la clé et les modèles. L’adresse commence par http:// ou https://, sans mot de passe dedans."),
            .unreachable: String(localized: "Cette adresse n’a pas donné la liste de ses modèles. Vérifie l’adresse et la clé, ou écris les modèles toi-même."),
            .conflict: String(localized: "La clé est faite pour cette adresse. Pour en changer, retire ce fournisseur et ajoute-le de nouveau."),
            .tooLarge: String(localized: "Cela fait trop de modèles. Écris seulement ceux qui te servent."),
            .unavailable: String(localized: "\(engine) n’a pas répondu : rien n’est enregistré."),
            .notFound: added == nil ? String(localized: "\(engine) est trop ancien pour cette adresse. Mets-le à jour.") : String(localized: "Ce fournisseur n’existe plus."),
        ]) {
            var isReplaced = true
            if let added {
                isReplaced = try await client.api.changeProvider(added.id, name: name, url: url, models: models, key: key, of: backend)
            } else {
                try await client.api.addProvider(name: name, url: url, models: models, key: key, to: backend)
            }
            key = ""
            onDone(!isReplaced ? .formerStays : hasKey ? .saved : nil)
            dismiss()
        }
    }

    private func remove(_ added: Providers.Added) {
        errand.run([.unavailable: String(localized: "\(engine) n’a pas répondu : \(added.name) n’est pas retiré."), .notFound: String(localized: "Ce fournisseur n’existe plus.")]) {
            try await client.api.removeProvider(added.id, from: backend)
            onDone(nil)
            dismiss()
        }
    }
}
