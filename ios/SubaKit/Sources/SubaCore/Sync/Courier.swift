import Foundation
import Synchronization

/// Carries requests in a session that goes on without the app. iOS starts the app again when they end.
final class Courier: NSObject, URLSessionDataDelegate {
    typealias Listener = @Sendable (_ id: String, Result<Data, any Error>) async -> Void

    private struct State {
        var listener: Listener?
        var answers: [Int: Data] = [:]
        var deliveries: [Task<Void, Never>] = []
        var onEnd: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    /// A background session only sends files.
    private let folder: URL
    private let session: Mutex<URLSession?> = Mutex(nil)

    init(configuration: URLSessionConfiguration, folder: URL) {
        self.folder = folder
        super.init()
        session.withLock { $0 = URLSession(configuration: configuration, delegate: self, delegateQueue: nil) }
    }

    /// Always the same name, so that iOS gives the session back after a restart.
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: "suba.outbox")
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return configuration
    }

    func listen(_ listener: @escaping Listener) {
        state.withLock { $0.listener = listener }
    }

    func carry(_ request: URLRequest, content: Data, id: String) {
        let file = file(id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try content.write(to: file)
        } catch {
            return  // no room left: it goes when the app opens
        }
        guard let task = session.withLock({ $0?.uploadTask(with: request, fromFile: file) }) else { return }
        task.taskDescription = id
        task.resume()
    }

    func cancel() async {
        for task in await session.withLock({ $0 })?.allTasks ?? [] { task.cancel() }
    }

    /// The session holds its delegate until this.
    func close() {
        session.withLock { $0?.invalidateAndCancel(); $0 = nil }
    }

    /// iOS started the app for this session: `action` tells it when everything is done.
    func whenDone(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.onEnd = action }
    }

    private func file(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state.withLock { $0.answers[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = task.taskDescription else { return }
        let response = task.response
        state.withLock { state in
            let body = state.answers.removeValue(forKey: task.taskIdentifier) ?? Data(), listener = state.listener
            let result = Result<Data, any Error> {
                if let error { throw error }
                try API.check(response, body: body)
                return body
            }
            // The file of a request that was cancelled may already be that of the next one.
            if error == nil { try? FileManager.default.removeItem(at: file(id)) }
            state.deliveries.append(Task { await listener?(id, result) })
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let (deliveries, onEnd) = state.withLock { state in
            defer { (state.deliveries, state.onEnd) = ([], nil) }
            return (state.deliveries, state.onEnd)
        }
        Task {
            for delivery in deliveries { await delivery.value }
            onEnd?()
        }
    }
}
