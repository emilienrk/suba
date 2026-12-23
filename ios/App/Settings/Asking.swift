import SubaCore
import SubaUI
import SwiftUI

/// What only the server has: asked for when a page opens, and again when the connection comes back.
@MainActor @Observable
final class Remote<Value> {
    private(set) var value: Value?
    private(set) var problem: String?

    func load(_ ask: () async throws -> Value, saying own: [APIError.Code: String] = [:]) async {
        do {
            (value, problem) = (try await ask(), nil)
        } catch {
            if !Task.isCancelled { problem = error.words(own) }
        }
    }

    /// What a change has just returned.
    func show(_ value: Value) { (self.value, problem) = (value, nil) }
}

/// In the place of what has not come yet: a wait, or why it does not come.
struct RemoteRow<Value>: View {
    let remote: Remote<Value>
    let retry: () async -> Void
    @State private var tries = 0

    var body: some View {
        if remote.value == nil {
            if let problem = remote.problem {
                VStack(alignment: .leading, spacing: 10) {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.danger)
                    Button("Réessayer") { tries += 1 }
                }
                .padding(.vertical, 4)
                .task(id: tries) { if tries > 0 { await retry() } }
                .accessibilityIdentifier("problem")
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 60).accessibilityIdentifier("loading")
            }
        }
    }
}

/// What a touch asks of the server, one thing at a time. The screen changes when the server says so, and a refusal is an alert.
@MainActor @Observable
final class Errand {
    private(set) var isRunning = false
    var problem: String?

    func run(_ own: [APIError.Code: String] = [:], _ work: @escaping @MainActor () async throws -> Void) {
        guard !isRunning else { return }
        isRunning = true
        Task {
            do { try await work() } catch { problem = error.words(own) }
            isRunning = false
        }
    }
}

extension View {
    func alert(_ errand: Errand) -> some View {
        alert("Ça n’a pas marché", isPresented: Binding { errand.problem != nil } set: { if !$0 { errand.problem = nil } }) {} message: {
            Text(errand.problem ?? "")
        }
    }
}

/// A switch that belongs to the server: it moves at once, and comes back if the server refuses.
struct ServerToggle<Label: View>: View {
    let isOn: Bool
    let change: (Bool) async throws -> Void
    @ViewBuilder let label: Label
    @State private var wanted: Bool?
    @State private var errand = Errand()
    @Environment(Client.self) private var client

    var body: some View {
        Toggle(isOn: Binding { wanted ?? isOn } set: { value in
            wanted = value
            errand.run {
                do { try await change(value) } catch { wanted = nil; throw error }
            }
        }) { label }
        .disabled(client.isOffline || errand.isRunning)
        .onChange(of: isOn) { wanted = nil }
        .alert(errand)
    }
}

extension Error {
    /// For the user. `own` is what a code means for the request at hand.
    func words(_ own: [APIError.Code: String] = [:]) -> String {
        guard let error = self as? APIError else {
            return self is URLError ? String(localized: "Le serveur est injoignable. Réessaie quand la connexion sera revenue.") : localizedDescription
        }
        if let words = own[error.code] { return words }
        return switch error.code {
        case .notFound: String(localized: "Il n’est plus sur le serveur.")
        case .conflict: String(localized: "Ce n’est pas possible pour l’instant.")
        case .tooLarge: String(localized: "C’est trop long pour le serveur.")
        case .unavailable: String(localized: "Il manque une partie facultative au serveur.")
        case .unreachable: String(localized: "Le service que ton serveur interroge ne répond pas. Réessaie plus tard.")
        case .noSpace: String(localized: "Le serveur n’a plus de place.")
        case .intercepted: String(localized: "Quelque chose, entre l’iPhone et ton serveur, a répondu à sa place. Réessaie plus tard.")
        default: String(localized: "Le serveur a refusé : \(error.message)")
        }
    }
}
