import SwiftUI
import UserNotifications

/// Probe 3: a notification, once unfolded, has the buttons of its own question. `NotificationContent` sets them.
@MainActor @Observable
final class NotificationProbe: NSObject {
    static let shared = NotificationProbe()

    private static let questions = [
        ("Je lance le nettoyage quand ?", ["Maintenant", "Cette nuit", "Jamais"]),
        ("Quel moteur pour la suite ?", ["Claude", "Codex"]),
        ("La table a 1,2 million de lignes. Je continue ?", ["Oui, continue", "Non", "Fais une copie d’abord", "Montre le plan"]),
    ]

    private(set) var log: [String] = UserDefaults.standard.stringArray(forKey: "notification") ?? []
    private var next = 0

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "QUESTION", actions: [], intentIdentifiers: [], options: []),
        ])
    }

    func ask() async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
            return write("✗ notifications refusées")
        }
        let (question, options) = Self.questions[next % Self.questions.count]
        next += 1
        let content = UNMutableNotificationContent()
        content.title = "Assistant"
        content.body = question
        content.categoryIdentifier = "QUESTION"
        content.userInfo = ["options": options]
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger))
        write("Question posée : \(options.joined(separator: " / "))")
    }

    func clear() {
        log = []
        UserDefaults.standard.set(log, forKey: "notification")
    }

    private func write(_ line: String) {
        log.append("\(Date.now.formatted(date: .omitted, time: .standard))  \(line)")
        UserDefaults.standard.set(log, forKey: "notification")
    }
}

extension NotificationProbe: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let isOpened = action == UNNotificationDefaultActionIdentifier
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        await write(isOpened ? "Notification touchée, sans bouton" : "✓ bouton reçu : \(typed ?? action)")
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

struct NotificationProbeScreen: View {
    private let probe = NotificationProbe.shared

    var body: some View {
        List {
            Section {
                Text("Touche le bouton, puis verrouille l’iPhone. Cinq secondes plus tard, appuie longuement sur la notification.")
                Text("Les boutons doivent être ceux de la question, et changer à chaque fois. « Répondre » ouvre le clavier.")
            }
            Section { Button("Poser une question dans 5 secondes") { Task { await probe.ask() } } }
            Section("Journal") {
                ForEach(probe.log.indices, id: \.self) { Text(probe.log[$0]).font(.footnote.monospaced()) }
                if !probe.log.isEmpty { Button("Effacer", role: .destructive) { probe.clear() } }
            }
        }
        .navigationTitle("Notification")
        .navigationBarTitleDisplayMode(.inline)
    }
}
