import LocalAuthentication
import SubaUI
import SwiftUI

/// A locked conversation asks for Touch ID, or the password, each time. It locks again when it is left, when its window
/// closes, and with the Mac: its screen or its lid. Not when another app comes in front, which happens all day long.
struct LockGate<Content: View>: View {
    let isLocked: Bool
    @ViewBuilder let content: Content
    @State private var isOpen = false
    @State private var problem: LocalizedStringKey?
    @State private var isAsking = false

    var body: some View {
        if !isLocked {
            content
        } else if isOpen {
            content
                .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))) { _ in isOpen = false }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in isOpen = false }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in isOpen = false }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
                    if ($0.object as? NSWindow)?.identifier?.rawValue == SubaMacApp.window { isOpen = false }
                }
        } else {
            ContentUnavailableView {
                Label("Discussion verrouillée", systemImage: "lock.fill")
            } description: {
                if let problem { Text(problem) }
            } actions: {
                Button("Ouvrir") { Task { await ask() } }.buttonStyle(.glassProminent).accessibilityIdentifier("unlock")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
            .task { await ask() }
        }
    }

    private func ask() async {
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        do {
            isOpen = try await Owner.confirm(String(localized: "Ouvrir une discussion verrouillée"))
        } catch let error as LAError where error.code == .passcodeNotSet {
            problem = "Choisis un mot de passe pour ta session de Mac pour pouvoir l’ouvrir."
        } catch {}  // cancelled: the button is there
    }
}
