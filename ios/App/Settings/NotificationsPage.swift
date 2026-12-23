import SubaCore
import SubaUI
import SwiftUI
import UserNotifications

extension Preferences {
    /// The Live Activities. The other choices are on the server, which has to know what not to send.
    static let liveActivity = "liveActivity"
}

/// What this iPhone rings for.
struct NotificationsPage: View {
    @Environment(Client.self) private var client
    @Environment(\.scenePhase) private var phase
    @AppStorage(Preferences.liveActivity) private var hasActivity = true
    @State private var status = UNAuthorizationStatus.authorized
    /// What was just chosen, until the server says the same.
    @State private var chosen: Device.Choices?
    @State private var hasFailed = false

    var body: some View {
        SettingsForm {
            if status != .authorized { permission }
            Section {
                choice("Une réponse est prête", \.answers)
                choice("Un agent me pose une question", \.questions)
                choice("Un agent a échoué", \.failures)
                choice("Tâches réussies", \.tasks)
            } footer: {
                Text("Tu peux répondre directement depuis la notification.").foregroundStyle(Palette.muted)
            }
            Section {
                Toggle("Suivi sur l’écran verrouillé", isOn: $hasActivity)
                choice("Masquer le contenu", \.hide)
            } footer: {
                Text("Masqué, le contenu ne quitte pas ton serveur : la notification dit seulement qu’il y a du nouveau. C’est toujours le cas d’une discussion verrouillée.").foregroundStyle(Palette.muted)
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase) { status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
        .onChange(of: hasActivity) { if !hasActivity { Task { await Activities.endAll() } } }
        .onChange(of: client.device?.notify) { chosen = nil }
        .alert("Pas enregistré", isPresented: $hasFailed) {} message: {
            Text("Le serveur est injoignable. Réessaie quand tu auras une connexion.")
        }
    }

    private var permission: some View {
        Section {
            if status == .notDetermined {
                Button("Autoriser les notifications") {
                    Task {
                        await Registration.askPermission()
                        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                    }
                }
            } else if let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
                Link("Ouvrir les réglages d’iOS", destination: settings)
            }
        } header: {
            Label("iOS ne montre pas les notifications de Suba", systemImage: "bell.slash").foregroundStyle(Palette.danger)
        }
    }

    private func choice(_ name: LocalizedStringKey, _ key: WritableKeyPath<Device.Choices, Bool>) -> some View {
        let current = chosen ?? client.device?.notify
        return Toggle(name, isOn: Binding {
            current?[keyPath: key] ?? false
        } set: { isOn in
            guard var choices = current else { return }
            choices[keyPath: key] = isOn
            chosen = choices
            Task {
                do {
                    try await client.api.changeDevice(client.api.pairing.device, DeviceChanges(notify: choices))
                } catch {
                    (chosen, hasFailed) = (nil, true)
                }
            }
        })
        .disabled(current == nil || client.isOffline)
    }
}
