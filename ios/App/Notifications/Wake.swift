import SubaCore
import UIKit

extension AppModel {
    /// Does something with the server, whether the app is on the screen or not: iOS starts it for a button of a notification or
    /// of a Live Activity, and leaves it some thirty seconds. The stream is open meanwhile, so what is done here is done like on
    /// the screens. What could not leave goes to iOS at the end.
    func wake(_ work: (Outside) async -> Void) async {
        start()
        guard let outside = Notifications.shared.follow() else { return }
        let client = outside.client, app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask {
            Task {
                await client.pause()
                app.endBackgroundTask(task)
            }
        }
        awake += 1
        client.resume()
        await work(outside)
        await outside.refresh()
        awake -= 1
        if awake == 0, app.applicationState == .background { await client.pause() }
        app.endBackgroundTask(task)
    }
}

extension AppModel {
    /// A button of a Live Activity.
    func wake(_ action: ActivityAction) async {
        await wake { outside in
            switch action {
            case .stop(let conversation, let message): await outside.stop(conversation, message: message)
            case .resume(let conversation, let message): await outside.resume(conversation, message: message)
            case .choose(let option, let block, let conversation, let message):
                await outside.choose(option, of: block, in: conversation, message: message)
            }
        }
    }
}
