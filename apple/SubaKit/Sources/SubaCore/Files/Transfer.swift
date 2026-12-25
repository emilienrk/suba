import Foundation
import Observation

/// How a file goes, to the server or from it. A view keeps the one of its file and follows it.
@MainActor @Observable
public final class Transfer {
    public enum State: Equatable, Sendable {
        /// Nothing is under way.
        case idle
        /// For its message to leave, or for the network.
        case waiting
        /// Between 0 and 1.
        case moving(Double)
        case failed(FileProblem)
    }

    public internal(set) var state = State.idle

    public nonisolated init() {}
}

/// One for each file, made when it is asked for.
@MainActor
final class Transfers {
    private var all: [String: Transfer] = [:]

    nonisolated init() {}

    subscript(_ file: String) -> Transfer {
        if let known = all[file] { return known }
        let new = Transfer()
        all[file] = new
        return new
    }

    /// Without an observation for nothing.
    func set(_ file: String, _ state: Transfer.State) {
        if self[file].state != state { self[file].state = state }
    }
}
