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

extension View {
    /// « Annuler » and « Enregistrer », on a sheet that changes something on the server.
    func saves(with errand: Errand, isReady: Bool, _ save: @escaping () -> Void, cancel: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annuler", action: cancel) }
            ToolbarItem(placement: .confirmationAction) {
                if errand.isRunning { ProgressView() } else { Button("Enregistrer", action: save).disabled(!isReady) }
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
    /// `isElsewhere`: a sheet that covers this view shows it.
    func alert(_ errand: Errand, isElsewhere: Bool = false) -> some View {
        alert("Ça n’a pas marché", isPresented: Binding { !isElsewhere && errand.problem != nil } set: { if !$0 { errand.problem = nil } }) {} message: {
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
        return own[error.code] ?? error.words
    }
}
