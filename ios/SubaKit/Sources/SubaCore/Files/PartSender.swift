import Foundation
import Synchronization

/// Sends the parts of files in a session that goes on without the app. iOS starts the app again when they are all over.
final class PartSender: NSObject, URLSessionDataDelegate {
    struct Part: Hashable, Sendable, LosslessStringConvertible {
        let file: String
        let number: Int

        init(_ file: String, _ number: Int) { (self.file, self.number) = (file, number) }

        init?(_ description: String) {
            let words = description.split(separator: "/")
            guard words.count == 2, let number = Int(words[1]) else { return nil }
            self.init(String(words[0]), number)
        }

        var description: String { "\(file)/\(number)" }
    }

    typealias Listener = @Sendable (Part, Result<Void, any Error>) async -> Void

    private struct State {
        var listener: Listener?
        var answers: [Int: Data] = [:]
        var deliveries: [Task<Void, Never>] = []
        var onEnd: (@Sendable () -> Void)?
        var session: URLSession?
    }

    private let state = Mutex(State())
    /// The session outlives the app, and knows how to wait.
    let isBackground: Bool

    init(configuration: URLSessionConfiguration) {
        isBackground = configuration.identifier != nil
        super.init()
        state.withLock { $0.session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil) }
    }

    /// Always the same name, so that iOS gives the session back after a restart.
    static let name = "suba.uploads"

    static func background(_ name: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: name)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpShouldSetCookies = false
        return configuration
    }

    private var session: URLSession? { state.withLock { $0.session } }

    func listen(_ listener: @escaping Listener) {
        state.withLock { $0.listener = listener }
    }

    /// The bytes are read from the disk as they leave.
    func send(_ part: Part, _ request: URLRequest, from file: URL, notBefore date: Date? = nil) {
        guard let task = session?.uploadTask(with: request, fromFile: file) else { return }
        task.taskDescription = part.description
        task.earliestBeginDate = date
        task.resume()
    }

    /// What is under way, with the bytes that already left.
    func running() async -> [Part: Int64] {
        let tasks = await session?.allTasks ?? []
        return Dictionary(tasks.compactMap { task in
            guard task.state != .completed, let part = task.taskDescription.flatMap(Part.init) else { return nil }
            return (part, task.countOfBytesSent)
        }) { max($0, $1) }
    }

    /// Null: all of them.
    func cancel(_ file: String?) async {
        for task in await session?.allTasks ?? [] where file == nil || task.taskDescription.flatMap(Part.init)?.file == file { task.cancel() }
    }

    /// Everything under way ends. The session holds its delegate until this.
    func close() {
        state.withLock { $0.session?.invalidateAndCancel(); $0.session = nil }
    }

    /// iOS started the app for this session: `action` tells it when everything is done.
    func whenDone(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.onEnd = action }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state.withLock { $0.answers[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let part = task.taskDescription.flatMap(Part.init) else { return }
        let response = task.response
        state.withLock { state in
            let body = state.answers.removeValue(forKey: task.taskIdentifier) ?? Data(), listener = state.listener
            let result = Result<Void, any Error> {
                if let error { throw error }
                try API.check(response, body: body)
            }
            state.deliveries.append(Task { await listener?(part, result) })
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
