import SafariServices
import SubaCore
import SubaUI
import SwiftUI

/// Signs a CLI in, from the quotas, an agent, or a conversation whose turn failed with `login`.
struct LoginSheet: View {
    let backend: String
    /// What it can sign in with. Null: asked of the server, which takes a few seconds.
    var accounts: [String]?
    var onDone: () -> Void = {}
    @Environment(Client.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var attempt: LoginAttempt?
    @State private var choices: [String]?
    @State private var asked: Ask?
    @State private var code = ""
    @State private var page: Page?
    @State private var errand = Errand()

    private struct Ask: Equatable { var account: String?; var id = UUID() }
    private struct Page: Identifiable { let url: URL; var id: URL { url } }

    private var name: String { Backend.name(backend) }

    var body: some View {
        NavigationStack {
            SettingsForm {
                switch attempt?.stage {
                case .waiting(let login): waiting(login)
                case .checking: wait("Le serveur vérifie la connexion…")
                case .done: done
                case .failed(let words): failed(words)
                case .starting: wait("\(name) prépare sa page de connexion…")
                case nil: if let choices, asked == nil { choose(choices) } else { wait("Un instant…") }
                }
            }
            .navigationTitle("Connecter \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer", systemImage: "xmark") { dismiss() } }
            }
        }
        .interactiveDismissDisabled(isUnderWay)
        .task { await begin() }
        .task(id: asked) { if let asked { await attempt?.start(account: asked.account) } }
        .onChange(of: attempt?.stage == .done) { if attempt?.stage == .done { page = nil; onDone() } }
        .onDisappear { if isUnderWay, let attempt { Task { await attempt.giveUp() } } }
        .fullScreenCover(item: $page) { SafariView(url: $0.url).ignoresSafeArea() }
        .alert(errand)
    }

    private var isUnderWay: Bool {
        switch attempt?.stage {
        case .starting, .waiting, .checking: true
        case .done, .failed, nil: false
        }
    }

    private func begin() async {
        guard attempt == nil else { return }
        let attempt = LoginAttempt(backend, api: client.api)
        self.attempt = attempt
        if await attempt.resume() { return }
        let found: [String]? = if let accounts { accounts } else {
            try? await client.api.backends().first { $0.name == backend }?.accounts
        }
        if let found, found.count > 1 { choices = found } else { asked = Ask() }
    }

    // MARK: Its stages

    private func wait(_ words: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            ProgressView()
            Text(words)
        }
        .padding(.vertical, 8)
    }

    private func choose(_ accounts: [String]) -> some View {
        Section("Avec quel compte ?") {
            ForEach(accounts, id: \.self) { account in
                Button { asked = Ask(account: account) } label: { Text(account).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }

    @ViewBuilder private func waiting(_ login: Login) -> some View {
        if !login.code.isEmpty {
            Section {
                HStack {
                    Text(login.code).font(.title2.monospaced().bold()).textSelection(.enabled).accessibilityIdentifier("code")
                    Spacer()
                    CopyButton(text: login.code)
                }
            } header: {
                Text("1. Le code à saisir")
            } footer: {
                Text("Il est copié quand tu ouvres la page.")
            }
        }
        Section {
            Button("Ouvrir la page", systemImage: "safari") {
                if !login.code.isEmpty { UIPasteboard.general.string = login.code }
                page = URL(string: login.link).map(Page.init)
            }
            .accessibilityIdentifier("open")
            HStack {
                Text(login.link).font(.footnote.monospaced()).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                Spacer()
                CopyButton(text: login.link)
            }
        } header: {
            Text(login.code.isEmpty ? "1. Connecte-toi" : "2. Connecte-toi")
        } footer: {
            Text("Tu peux aussi ouvrir le lien sur un autre appareil. Ton mot de passe ne passe pas par Suba.")
        }
        if login.takesCode {
            Section("2. Le code que la page te donne") {
                TextField("Colle-le ici", text: $code).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textContentType(.oneTimeCode).onSubmit(give).accessibilityIdentifier("answer")
                Button("Valider", action: give).disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || errand.isRunning)
            }
        } else {
            Section { wait("En attente de ta connexion…") }
        }
    }

    private var done: some View {
        Section {
            Label("\(name) est connecté", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.live)
            Button("Terminé") { dismiss() }
        }
    }

    private func failed(_ words: String?) -> some View {
        Section {
            Label(words == nil ? "Le serveur ne répond pas" : "\(name) n’est pas connecté", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.danger)
            Button("Recommencer") {
                (code, asked) = ("", Ask(account: asked?.account))
            }
        } footer: {
            if let words, !words.isEmpty { Text("Ce que dit \(name) : \(words)") }
        }
    }

    private func give() {
        errand.run([.conflict: String(localized: "Le serveur n’attend plus ce code. Recommence.")]) { try await attempt?.give(code: code) }
    }
}

private struct CopyButton: View {
    let text: String
    @State private var isCopied = false

    var body: some View {
        Button(isCopied ? "Copié" : "Copier", systemImage: isCopied ? "checkmark" : "square.on.square") {
            UIPasteboard.general.string = text
            isCopied = true
        }
        .labelStyle(.iconOnly)
        .contentTransition(.symbolEffect(.replace))
        .buttonStyle(.borderless)
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }
}

/// In the app: a link opened by iOS could go to the app of the provider, which would not know what to do with it.
private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
