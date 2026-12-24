import SubaCore
import SubaUI
import SwiftUI

/// « Relier cet iPhone à ton serveur »: the first screen, and the last one of a device that was removed.
struct PairScreen: View {
    let app: AppModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @State private var isScanning = false
    @State private var isPairing = false
    @State private var problem: Problem?
    /// The server did not answer: its link stays, to be tried again with the same code.
    @State private var isUnanswered = false
    @State private var tries = 0
    /// Its server answered just after a failure: tried again at once, but not forever.
    @State private var retried: PairingLink?
    @AccessibilityFocusState private var isProblemRead: Bool

    private struct Attempt: Equatable { var link: PairingLink?, number: Int }

    private enum Problem: Equatable { case refused(LocalizedStringKey), silent(String), localNetworkDenied }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if problem == nil { Logo(size: 96, isBusy: isPairing).padding(.top, typeSize.isAccessibilitySize ? 8 : 56).padding(.bottom, 32) }
                Text("Relier cet iPhone à ton serveur").font(.title.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                if app.goodbye == .removed {
                    Text("Le serveur ne connaît plus cet iPhone. Ses données ont été effacées d’ici.")
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                }
                if let problem { card(problem).padding(.top, 24) }
                VStack(alignment: .leading, spacing: 16) {
                    step(1, "Lance `suba pair` sur ton serveur.")
                    step(2, "Scanne le QR code, valable 5 minutes.")
                    step(3, "La clé reste sur ton iPhone.")
                }
                .padding(.top, 32)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 10) {
                Button { isScanning = true } label: {
                    Group { if isPairing { ProgressView().accessibilityLabel("Connexion au serveur") } else { Text("Scanner le QR code") } }
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                .disabled(isPairing)
                if isPairing { Text("Connexion à \(address)…").font(.footnote).foregroundStyle(Palette.muted) }
            }
            .padding(.horizontal, 24)
            .padding(.top, typeSize.isAccessibilitySize ? 8 : 0)
            .padding(.bottom, 8)
            // The largest texts would show all around the button.
            .background(typeSize.isAccessibilitySize ? Palette.background : .clear)
        }
        .sheet(isPresented: $isScanning) {
            ScannerSheet { link in
                isScanning = false
                app.link = link
                tries += 1
            }
        }
        .task(id: Attempt(link: app.link, number: tries)) { if let link = app.link { await pair(link) } }
        // After what iOS asked, or a detour by the settings, the network may be there.
        .onChange(of: phase) { if phase == .active, isUnanswered { tries += 1 } }
    }

    /// Never the code of the link.
    private var address: String {
        app.link?.url.formatted(.url.port(.always).path(.omitWhen(.path, matches: ["/"]))) ?? ""
    }

    private func card(_ problem: Problem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                switch problem {
                case .refused(let words): title(words)
                case .silent: title("Le serveur ne répond pas")
                case .localNetworkDenied: title("iOS interdit le réseau local à Suba")
                }
                if app.link != nil { Text(verbatim: address).font(.callout.monospaced()).textSelection(.enabled).accessibilityIdentifier("address") }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("problem")
            .accessibilityFocused($isProblemRead)
            switch problem {
            case .refused: EmptyView()
            case .silent(let reason):
                Text("iOS dit : \(reason)").font(.footnote).foregroundStyle(Palette.muted)
                Text("À vérifier").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                check("wifi", "Si cette adresse est locale, l’iPhone et le serveur doivent être sur le même réseau.")
                check("lock.shield", "Un VPN, sur l’iPhone ou sur le Mac, peut les séparer : coupe-le, sauf si cette adresse passe par lui.")
                check("server.rack", "Suba doit être lancé sur le serveur.")
                Button("Réessayer") { tries += 1 }.fontWeight(.semibold).foregroundStyle(Palette.link).accessibilityIdentifier("retry")
            case .localNetworkDenied:
                Text("Active « Réseau local » dans les réglages de Suba, puis reviens ici : l’app réessaiera seule.")
                Button("Ouvrir les réglages") { if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) } }
                    .fontWeight(.semibold).foregroundStyle(Palette.link)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Palette.card, in: .rect(cornerRadius: 20))
    }

    private func title(_ words: LocalizedStringKey) -> some View {
        Label(words, systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(Palette.danger)
    }

    private func check(_ symbol: String, _ words: LocalizedStringKey) -> some View {
        Label { Text(words) } icon: { Image(systemName: symbol).foregroundStyle(Palette.muted).frame(minWidth: 24) }.font(.subheadline)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number).font(.headline).foregroundStyle(Palette.muted).frame(minWidth: 20)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func pair(_ link: PairingLink) async {
        (isPairing, isUnanswered, problem) = (true, false, nil)
        do {
            try await app.pair(link)
            app.link = nil
        } catch {
            guard !Task.isCancelled else { return }  // another attempt has begun
            if let error = error as? URLError, error.code != .appTransportSecurityRequiresSecureConnection {
                isUnanswered = true
                // Not while iOS asks for the local network: it refuses it until the user has said yes.
                if UIApplication.shared.applicationState == .active { show(.silent(error.localizedDescription)) }
                await follow(link)
            } else {
                show(.refused(Self.words(error)))
            }
        }
    }

    private func show(_ problem: Problem) {
        (self.problem, isPairing) = (problem, false)
        isProblemRead = true
    }

    /// Why nothing answers, then a new attempt if something does in the end.
    private func follow(_ link: PairingLink) async {
        var hasWaited = false
        for await reach in Reach.following(link.url) {
            switch reach {
            case .localNetworkDenied where problem != nil: problem = .localNetworkDenied
            case .answers where !Task.isCancelled && (hasWaited || retried != link): (retried, tries) = (link, tries + 1)
            default: break
            }
            hasWaited = true
        }
    }

    private static func words(_ error: any Error) -> LocalizedStringKey {
        switch error {
        case let error as APIError:
            switch error.code {
            case .expired: "Ce code a expiré, ou il a déjà servi. Relance `suba pair` sur le serveur."
            case .intercepted: "Accès refusé avant d’arriver au serveur, par exemple par Cloudflare. Vérifie `api.headers` dans sa configuration."
            default: "Le serveur a refusé cet iPhone. Relance `suba pair`, puis scanne le nouveau code."
            }
        case is URLError: "iOS n’accepte une adresse en `http` que sur un réseau local. Mets une adresse en `https` dans `api.url`, sur le serveur."
        default: "L’iPhone n’a pas pu garder sa clé. Déverrouille-le, puis réessaie."
        }
    }
}
