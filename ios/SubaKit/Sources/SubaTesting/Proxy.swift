import Foundation
import Network
import Synchronization

/// A bad network between the app and its server.
public final class Proxy: Sendable {
    private struct State {
        var listener: NWListener?
        var links: [ObjectIdentifier: (NWConnection, NWConnection)] = [:]
        var isStalled = false
        /// How many bytes each connection lives for. The last one repeats.
        var cuts: [Int] = []
        /// How many bytes each connection can send to the server.
        var uplink: Int?
        /// How late what comes to each connection is, in milliseconds. The last one repeats.
        var delays: [Int] = []
        var accepted = 0
    }

    public let port: UInt16
    private let target: UInt16
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "proxy")

    /// Open at once.
    public init(to target: UInt16) async throws {
        self.target = target
        let listener = try NWListener(using: .tcp)
        port = try await withCheckedThrowingContinuation { continuation in
            listener.newConnectionHandler = { $0.cancel() }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        state.withLock { $0.listener = listener }
    }

    deinit {
        state.withLock { $0.listener?.cancel() }
    }

    /// How many connections came.
    public var accepted: Int { state.withLock { $0.accepted } }

    /// Every connection dies, and nothing answers any more.
    public func close() {
        state.withLock { $0.listener?.cancel(); $0.listener = nil }
        cut()
    }

    public func open() async throws {
        guard state.withLock({ $0.listener == nil }) else { return }
        for attempt in 0... {  // the port may take an instant to be free again
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            let isReady = await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: continuation.resume(returning: true)
                    case .failed, .waiting: continuation.resume(returning: false)
                    default: return
                    }
                    listener.stateUpdateHandler = nil
                }
                listener.start(queue: .global())
            }
            if isReady { return state.withLock { $0.listener = listener } }
            listener.cancel()
            if attempt == 40 { throw TrialServer.Problem(description: "the port \(port) is taken") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The connections die, and new ones work.
    public func cut() {
        let links = state.withLock { state in
            defer { state.links.removeAll() }
            return state.links
        }
        for (one, other) in links.values {
            one.forceCancel()
            other.forceCancel()
        }
    }

    /// The connections stay open without a word, like those of a network that went away.
    public func stall(_ isStalled: Bool) {
        state.withLock { $0.isStalled = isStalled }
    }

    /// Each connection from now on dies after it was given a number of bytes around this one, always the same ones for a seed. Null: none does.
    public func cutConnections(after bytes: Int?, seed: UInt64 = 1) {
        var number = seed
        let cuts = bytes.map { bytes in
            (0..<1_000).map { _ in
                number = number &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return 1 + Int((number >> 33) % UInt64(2 * bytes))
            }
        }
        state.withLock { $0.cuts = cuts ?? [] }
    }

    /// Each connection from now on dies once it has sent this much to the server. Null: none does.
    public func cutUploads(after bytes: Int?) {
        state.withLock { $0.uplink = bytes }
    }

    /// Some connections are slower than others: the answer to a request may come after what the stream says of it.
    public func slowConnections(upTo milliseconds: Int, seed: UInt64) {
        var number = seed &+ 1
        let delays = (0..<1_000).map { _ in
            number = number &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((number >> 33) % UInt64(milliseconds))
        }
        state.withLock { $0.delays = delays }
    }

    private func accept(_ connection: NWConnection) {
        let other = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: target)!, using: .tcp)
        let (limit, uplink, delay) = state.withLock { state in
            state.accepted += 1
            state.links[ObjectIdentifier(connection)] = (connection, other)
            return (state.cuts.count > 1 ? state.cuts.removeFirst() : state.cuts.first, state.uplink,
                    (state.delays.count > 1 ? state.delays.removeFirst() : state.delays.first) ?? 0)
        }
        connection.start(queue: queue)
        other.start(queue: queue)
        pump(from: connection, to: other, limit: uplink, delay: 0) { [weak self] in self?.end(connection) }
        pump(from: other, to: connection, limit: limit, delay: delay) { [weak self] in self?.end(connection) }
    }

    private func end(_ connection: NWConnection) {
        guard let (one, other) = state.withLock({ $0.links.removeValue(forKey: ObjectIdentifier(connection)) }) else { return }
        one.cancel()
        other.cancel()
    }

    private func pump(from source: NWConnection, to target: NWConnection, limit: Int?, delay: Int, onEnd: @escaping @Sendable () -> Void) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isOver, error in
            guard let self, error == nil else { return onEnd() }
            if state.withLock({ $0.isStalled }) { return }  // what comes is lost, and nobody is told
            let all = data ?? Data(), sent = all.prefix(limit ?? all.count), left = limit.map { $0 - sent.count }
            queue.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                target.send(content: sent, completion: .contentProcessed { error in
                    if error != nil || isOver || left == 0 { return onEnd() }
                    self.pump(from: source, to: target, limit: left, delay: delay, onEnd: onEnd)
                })
            }
        }
    }
}
