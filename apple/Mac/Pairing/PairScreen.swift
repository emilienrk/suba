import SubaCore
import SubaUI
import SwiftUI

/// « Relier ce Mac à ton serveur »: the first screen, and the last one of a Mac that was removed.
struct PairScreen: View {
    let app: AppModel
    @Environment(\.openURL) private var openURL
    @State private var text = ""
    @State private var isPairing = false
    @State private var problem: Problem?
    /// The server did not answer: its link stays, to be tried again with the same code.
    @State private var isUnanswered = false
    @State private var tries = 0
    /// Its server answered just after a failure: tried again at once, but not forever.
    @State private var retried: PairingLink?
    @FocusState private var isFieldFocused: Bool
    @AccessibilityFocusState private var isProblemRead: Bool

    private struct Attempt: Equatable { var link: PairingLink?, number: Int }

    private enum Problem: Equatable { case refused(LocalizedStringKey), silent(String), localNetworkDenied }

    var body: some View {
        VStack(spacing: 24) {
            if problem == nil { Logo(size: 88, isBusy: isPairing).padding(.bottom, 8) }
            VStack(spacing: 6) {
                Text("Relier ce Mac à ton serveur").font(.title.bold()).accessibilityAddTraits(.isHeader)
                if app.goodbye == .removed {
                    Text("Le serveur ne connaît plus ce Mac. Ses données ont été effacées d’ici.").foregroundStyle(Palette.muted)
                }
            }
            .multilineTextAlignment(.center)
            if let problem { card(problem) }
            VStack(alignment: .leading, spacing: 10) {
                step(1, "Lance `suba pair` sur ton serveur.")
                step(2, "Colle ici le lien qu’il affiche, valable 5 minutes.")
                step(3, "La clé reste sur ton Mac.")
            }
            ZStack {
                HStack(spacing: 8) {
                    TextField("Lien", text: $text, prompt: Text(verbatim: "suba://pair#…"))
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .focused($isFieldFocused)
                        .onChange(of: text, changed)
                        .onSubmit { if !text.isEmpty { take(text) } }
                        .accessibilityIdentifier("link")
                    // Unlike a button of our own, macOS lets it read the clipboard without a question.
                    PasteButton(payloadType: String.self) { if let pasted = $0.first { take(pasted) } }
                }
                .opacity(isPairing ? 0 : 1)
                .disabled(isPairing)
                .accessibilityHidden(isPairing)
                if isPairing { Text("Connexion à \(address)…").foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle) }
            }
            .controlSize(.large)
        }
        .frame(width: 400)  // narrower, its lines would make the window as tall as the screen
        .fixedSize(horizontal: false, vertical: true)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .onAppear { isFieldFocused = true }
        .task(id: Attempt(link: app.link, number: tries)) { if let link = app.link { await pair(link) } }
        // After a detour by the settings, the network may be there.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if isUnanswered { tries += 1 } }
    }

    // MARK: The link

    /// Taken as soon as it is pasted. What was typed letter by letter waits for the return key.
    private func changed(_ former: String, _ now: String) {
        if Self.link(now) != nil || now.count > former.count + 1 { take(now) }
    }

    /// Whatever it is, it does not stay on the screen: it holds a code.
    private func take(_ pasted: String) {
        text = ""
        guard !isPairing else { return }
        if let link = Self.link(pasted) {
            app.link = link
            tries += 1
        } else {
            (app.link, isUnanswered) = (nil, false)
            show(.refused("Ce n’est pas un lien de `suba pair`. Copie-le en entier, de `suba://` à la fin."))
        }
    }

    /// A terminal cuts it into lines.
    private static func link(_ text: String) -> PairingLink? { URL(string: text.filter { !$0.isWhitespace }).flatMap(PairingLink.init) }

    /// Never the code of the link.
    private var address: String {
        app.link?.url.formatted(.url.port(.always).path(.omitWhen(.path, matches: ["/"]))) ?? ""
    }

    // MARK: What went wrong

    private func card(_ problem: Problem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                switch problem {
                case .refused(let words): title(words)
                case .silent: title("Le serveur ne répond pas")
                case .localNetworkDenied: title("macOS interdit le réseau local à Suba")
                }
                if app.link != nil { Text(verbatim: address).font(.callout.monospaced()).textSelection(.enabled).accessibilityIdentifier("address") }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("problem")
            .accessibilityFocused($isProblemRead)
            switch problem {
            case .refused: EmptyView()
            case .silent(let reason):
                Text("macOS dit : \(reason)").font(.callout).foregroundStyle(Palette.muted)
                check("wifi", "Si cette adresse est locale, ce Mac et le serveur doivent être sur le même réseau.")
                check("lock.shield", "Un VPN peut les séparer : coupe-le, sauf si cette adresse passe par lui.")
                check("server.rack", "Suba doit être lancé sur le serveur.")
                Button("Réessayer") { tries += 1 }.accessibilityIdentifier("retry")
            case .localNetworkDenied:
                Text("Active Suba dans Confidentialité et sécurité, Réseau local, puis reviens ici : l’app réessaiera seule.")
                Button("Ouvrir les réglages") {
                    if let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") { openURL(settings) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Palette.card, in: .rect(cornerRadius: 12))
    }

    private func title(_ words: LocalizedStringKey) -> some View {
        Label(words, systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(Palette.danger)
    }

    private func check(_ symbol: String, _ words: LocalizedStringKey) -> some View {
        Label { Text(words) } icon: { Image(systemName: symbol).foregroundStyle(Palette.muted).frame(minWidth: 20) }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number, format: .number).fontWeight(.semibold).foregroundStyle(Palette.muted)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: The attempt

    private func pair(_ link: PairingLink) async {
        (isPairing, isUnanswered, problem) = (true, false, nil)
        do {
            try await app.pair(link)
            app.link = nil
        } catch {
            guard !Task.isCancelled else { return }  // another attempt has begun
            if let error = error as? URLError, error.code != .appTransportSecurityRequiresSecureConnection {
                isUnanswered = true
                show(.silent(error.localizedDescription))
                await follow(link)
            } else {
                show(.refused(Self.words(error)))
            }
        }
    }

    private func show(_ problem: Problem) {
        (self.problem, isPairing) = (problem, false)
        (isProblemRead, isFieldFocused) = (true, true)
    }

    /// Why nothing answers, then a new attempt if something does in the end: the server may be started while this screen is there.
    private func follow(_ link: PairingLink) async {
        var hasWaited = false
        while !Task.isCancelled {
            looking: for await reach in Reach.following(link.url) {
                switch reach {
                case .answers:
                    if !Task.isCancelled, hasWaited || retried != link { (retried, tries) = (link, tries + 1) }
                    return
                case .localNetworkDenied: problem = .localNetworkDenied  // macOS says when this changes
                case .silent: break looking
                }
                hasWaited = true
            }
            hasWaited = true
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private static func words(_ error: any Error) -> LocalizedStringKey {
        switch error {
        case let error as APIError:
            switch error.code {
            case .expired: "Ce code a expiré, ou il a déjà servi. Relance `suba pair` sur le serveur."
            case .intercepted: "Accès refusé avant d’arriver au serveur, par exemple par Cloudflare. Vérifie `api.headers` dans sa configuration."
            default: "Le serveur a refusé ce Mac. Relance `suba pair`, puis colle le nouveau lien."
            }
        case is URLError: "macOS n’accepte une adresse en `http` que sur un réseau local. Mets une adresse en `https` dans `api.url`, sur le serveur."
        default: "Ce Mac n’a pas pu garder sa clé dans son trousseau. Relance `suba pair`, puis colle le nouveau lien."
        }
    }
}
