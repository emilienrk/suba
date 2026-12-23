import Foundation
import SubaTesting
import Testing
@testable import SubaCore

/// The server of this repository, with its fake agents.
func launch() async throws -> LaunchedServer {
    let repository = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    return try await LaunchedServer(repository: repository.appending(path: "server"))
}

func pair(_ server: TrialServer, port: UInt16? = nil, name: String = "Test") async throws -> Credentials {
    try await API.pair(#require(PairingLink(server.link(port: port))), name: name)
}

func until(
    _ what: Comment, seconds: Double = 20, isolation: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool
) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while try await !condition() {
        try #require(ContinuousClock.now < end, what)
        try await Task.sleep(for: .milliseconds(30))
    }
}
