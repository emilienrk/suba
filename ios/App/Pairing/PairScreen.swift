import SubaCore
import SubaUI
import SwiftUI

/// « Relier cet iPhone à ton serveur »: the first screen, and the last one of a device that was removed.
struct PairScreen: View {
    let app: AppModel
    @State private var isScanning = false
    @State private var isPairing = false
    @State private var problem: LocalizedStringKey?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Relier cet iPhone à ton serveur").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(app.goodbye == .removed ? "Le serveur ne connaît plus cet iPhone. Ses données ont été effacées d’ici." : "Une seule fois, à la première ouverture.")
                    .foregroundStyle(Palette.muted)
                    .padding(.top, 8)
                Image(systemName: "qrcode")
                    .font(.system(size: 92, weight: .light))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .background(Palette.card, in: .rect(cornerRadius: 28))
                    .padding(.vertical, 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 18) {
                    step(1, "Sur le serveur, tu tapes `suba pair`. Un QR code s’affiche.")
                    step(2, "Tu le scannes ici. Il contient l’adresse du serveur et un code valable 5 minutes.")
                    step(3, "L’iPhone crée sa clé et la garde. Le serveur ne reconnaît plus que lui.")
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.danger)
                        .padding(.top, 24)
                        .accessibilityIdentifier("problem")
                }
            }
            .padding(24)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button { isScanning = true } label: {
                    Group { if isPairing { ProgressView() } else { Text("Scanner le QR code") } }
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(Palette.accent)
                .disabled(isPairing)
                Text("Pas de mot de passe à retenir").font(.footnote).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $isScanning) {
            ScannerSheet { link in
                isScanning = false
                app.link = link
            }
        }
        .task(id: app.link) {
            guard let link = app.link else { return }
            await pair(link)
            app.link = nil
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number).font(.headline).frame(width: 20)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func pair(_ link: PairingLink) async {
        (isPairing, problem) = (true, nil)
        defer { isPairing = false }
        do { try await app.pair(link) } catch { problem = Self.words(error) }
    }

    private static func words(_ error: any Error) -> LocalizedStringKey {
        switch error {
        case let error as APIError:
            switch error.code {
            case .expired: "Ce code a expiré, ou il a déjà servi. Relance `suba pair` sur le serveur."
            case .intercepted: "Accès refusé avant d’arriver au serveur, par exemple par Cloudflare. Vérifie `api.headers` dans sa configuration."
            default: "Le serveur a refusé cet iPhone. Relance `suba pair`, puis scanne le nouveau code."
            }
        case is URLError: "Le serveur est injoignable. Vérifie qu’il tourne, et que ton iPhone peut atteindre son adresse."
        default: "L’iPhone n’a pas pu garder sa clé. Déverrouille-le, puis réessaie."
        }
    }
}
