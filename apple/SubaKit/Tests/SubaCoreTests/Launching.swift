import Foundation
import GRDB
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

/// A server, an iPhone whose network can be cut, and another device.
struct Scene {
    let launched: LaunchedServer
    let proxy: Proxy
    let credentials: Credentials
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let other: API

    @MainActor init() async throws {
        launched = try await launch()
        proxy = try await Proxy(to: launched.server.port)
        credentials = try await pair(launched.server, port: proxy.port, name: "iPhone")
        other = API(try await pair(launched.server, name: "Mac"), shelf: .none)
    }

    /// The app, started again if it was before.
    @MainActor func start() throws -> (Client, Replies) {
        let client = try Client(api: API(credentials, shelf: .none), store: Store(folder: folder), folder: folder, shared: nil,
                                background: .default)
        client.resume()
        return (client, Replies(client, folder: folder))
    }

    func received(_ conversation: String) async throws -> [String] {
        let database = try DatabaseQueue(path: launched.server.database.path(percentEncoded: false))
        return try await database.read {
            try String.fetchAll($0, sql: "SELECT text FROM messages WHERE role = 'user' AND conversation_id = ? ORDER BY position",
                                arguments: [conversation])
        }
    }
}
