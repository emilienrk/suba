import SubaCore
import SwiftUI

@main
struct SubaApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            // `-trial long`: the measures of the message list, for the tests only.
            if let trial = TrialScreen.asked { trial } else { RootView(app: .shared) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        Notifications.shared.start()
        Quick.app = AppModel.shared
        if TrialScreen.asked == nil { AppModel.shared.start() }
        return true
    }

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Notifications.shared.registered(token)
    }

    /// The server says without a word that a notification may have nothing left to say. iOS allows it a few times an hour, and never
    /// once the user has closed the app: the next launch does the same.
    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let revision = info["rev"] as? Int else { return .noData }
        await AppModel.shared.wake { await $0.catchUp(to: revision) }
        return .newData
    }

    /// Something that waited in the outbox has left while the app was closed.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String) async {
        guard let client = AppModel.shared.client else { return }
        await withCheckedContinuation { continuation in client.whenDelivered(identifier) { continuation.resume() } }
    }
}
