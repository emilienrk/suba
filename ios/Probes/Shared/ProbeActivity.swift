import ActivityKit
import AppIntents

/// Throwaway, for the first probe of A1. Compiled in the app and in its widgets.
struct ProbeActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        /// Between 0 and 1.
        var level: Double
    }

    var startedAt: Date
}

struct StopProbeIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Arrêter la sonde"
    static let isDiscoverable = false

    /// Set by the app, where iOS runs this intent.
    @MainActor static var stop: (@MainActor @Sendable () async -> Void)?

    func perform() async throws -> some IntentResult {
        await Self.stop?()
        return .result()
    }
}
