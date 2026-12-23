import LocalAuthentication
import SubaUI
import SwiftUI

/// Face ID, or the code of the iPhone.
enum Owner {
    static func confirm(_ reason: String) async throws -> Bool {
        try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}

/// A locked conversation asks for Face ID, or the code, each time. It locks again when it is left, and when the app is.
struct LockGate<Content: View>: View {
    let isLocked: Bool
    @ViewBuilder let content: Content
    @Environment(\.scenePhase) private var phase
    @State private var isOpen = false
    @State private var problem: LocalizedStringKey?
    @State private var isAsking = false

    var body: some View {
        if !isLocked {
            content
        } else if isOpen {
            content
                // The app switcher keeps a picture of the app.
                .overlay { if phase != .active { Palette.background.ignoresSafeArea() } }
                .onChange(of: phase) { if phase == .background { isOpen = false } }
        } else {
            ContentUnavailableView {
                Label("Discussion verrouillée", systemImage: "lock.fill")
            } description: {
                if let problem { Text(problem) }
            } actions: {
                Button("Ouvrir avec Face ID") { Task { await ask() } }.buttonStyle(.glassProminent).accessibilityIdentifier("unlock")
            }
            .background(Palette.background)
            .toolbarVisibility(.hidden, for: .tabBar)
            .task(id: phase) { if phase == .active { await ask() } }
        }
    }

    private func ask() async {
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        do {
            isOpen = try await Owner.confirm(String(localized: "Ouvrir une discussion verrouillée"))
        } catch let error as LAError where error.code == .passcodeNotSet {
            problem = "Choisis un code dans les réglages de ton iPhone pour pouvoir l’ouvrir."
        } catch {}  // cancelled: the button is there
    }
}
