import Foundation
import Synchronization

/// `URLSession.download(for:)` says nothing until its end: its task does, one percent at a time.
final class DownloadFollower: NSObject, URLSessionTaskDelegate {
    private let progress: @Sendable (Double) -> Void
    private let state = Mutex<(last: Double, observation: NSKeyValueObservation?)>((0, nil))

    init(_ progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let observation = task.progress.observe(\.fractionCompleted) { [weak self] all, _ in self?.moved(to: all.fractionCompleted) }
        state.withLock { $0.observation = observation }
    }

    private func moved(to fraction: Double) {
        let isWorthIt = state.withLock { state in
            guard fraction - state.last >= 0.01 else { return false }
            state.last = fraction
            return true
        }
        if isWorthIt { progress(fraction) }
    }
}
