import SubaCore
import UIKit

extension AppModel {
    /// Does something with the server, whether the app is on the screen or not: iOS starts it for a button of a notification or
    /// of a Live Activity, and leaves it some thirty seconds. The stream is open meanwhile, so what is done here is done like on
    /// the screens. What could not leave goes to iOS at the end.
    func wake(_ work: (Outside) async -> Void) async {
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask {
            Task {
                if self.waiting == 0 { await self.client?.pause() }
                app.endBackgroundTask(task)
            }
        }
        await stayAwake(work)
        app.endBackgroundTask(task)
    }

    /// The same for a shortcut, to which iOS may leave much more time: it cancels this when that is over. Null: this iPhone is not paired.
    func waitAwake<Value>(_ work: (Outside) async throws -> Value) async throws -> Value? {
        waiting += 1
        defer { waiting -= 1 }
        return try await stayAwake(work)
    }

    private func stayAwake<Value>(_ work: (Outside) async throws -> Value) async rethrows -> Value? {
        start()
        guard let outside = Notifications.shared.follow() else { return nil }
        let client = outside.client, app = UIApplication.shared
        awake += 1
        client.resume()
        defer {
            // Even when the time is over: suspended with the stream open, the iPhone would still pass for one that somebody reads, and nothing
            // would ring.
            let end = app.beginBackgroundTask()
            await outside.refresh()
            outside.drawWidget()
            awake -= 1
            if awake == 0, app.applicationState == .background { await client.pause() }
            app.endBackgroundTask(end)
        }
        return try await work(outside)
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
