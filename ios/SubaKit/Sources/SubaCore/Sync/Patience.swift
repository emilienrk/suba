import Foundation

/// How long to wait between two attempts: none at first, then longer and longer. Good news cuts the wait short.
actor Patience {
    static let delays: [Double] = [0, 1, 2, 5, 10, 30]

    private var attempt = 0
    private var nap: Task<Void, Never>?

    /// Returns early after `wake`, or when the task that waits is cancelled.
    func wait() async {
        let delay = Self.delays[min(attempt, Self.delays.count - 1)]
        attempt += 1
        guard delay > 0, !Task.isCancelled else { return }
        let nap = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
        self.nap = nap
        await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
        self.nap = nil
    }

    /// It worked: the next problem is a new one.
    func reset() {
        attempt = 0
    }

    /// The network is back, or the app is.
    func wake() {
        attempt = 0
        nap?.cancel()
    }
}
