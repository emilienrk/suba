import Foundation
import Network

/// Whether something answers at the address of a server. Network framework knows what `URLError` does not say: that the user
/// does not let the app use the local network.
public enum Reach: Sendable {
    case answers, silent, localNetworkDenied

    /// Ends with the first answer. Until then, iOS tries again by itself when the network or the permission changes.
    public static func following(_ url: URL) -> AsyncStream<Reach> {
        AsyncStream { continuation in
            let port = url.port.flatMap { NWEndpoint.Port(rawValue: UInt16(clamping: $0)) } ?? (url.scheme == "https" ? .https : .http)
            let options = NWProtocolTCP.Options()
            options.connectionTimeout = 5
            let connection = NWConnection(host: NWEndpoint.Host(url.host(percentEncoded: false) ?? ""), port: port, using: NWParameters(tls: nil, tcp: options))
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .ready:
                    continuation.yield(.answers)
                    continuation.finish()
                case .waiting:
                    continuation.yield(connection?.currentPath?.unsatisfiedReason == .localNetworkDenied ? .localNetworkDenied : .silent)
                case .failed:
                    continuation.yield(.silent)
                    continuation.finish()
                default: break
                }
            }
            continuation.onTermination = { _ in connection.cancel() }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }
}
