import Foundation

/// The token of this device, asked for again when the server does not know it any more. Requests that need one at the same
/// time wait for the same answer.
actor Access {
    /// Where the token outlives the app, and where the extensions find it.
    struct Shelf: Sendable {
        var read: @Sendable () -> String?
        var write: @Sendable (String) -> Void

        static func keychain(of device: String) -> Shelf {
            Shelf(read: { Keychain.read("token").map { String(decoding: $0, as: UTF8.self) } }, write: { token in
                // It may have been unpaired while the server answered: the next one must not find this token.
                if Credentials.load()?.pairing.device == device { try? Keychain.write("token", Data(token.utf8)) }
            })
        }
        static let none = Shelf(read: { nil }, write: { _ in })
    }

    private let credentials: Credentials
    private let shelf: Shelf
    private var token: String?
    private var renewal: Task<String, Error>?
    private var lastDate: Int64 = 0
    /// How far the server's clock is from ours, in milliseconds.
    private var offset: Int64 = 0

    init(_ credentials: Credentials, shelf: Shelf) {
        self.credentials = credentials
        self.shelf = shelf
        token = shelf.read()
    }

    /// `refused` is the token that the server has just refused.
    func token(insteadOf refused: String? = nil, ask: @escaping @Sendable (Data) async throws -> Data) async throws -> String {
        if let token, token != refused { return token }
        if let renewal { return try await Self.value(of: renewal) }
        let renewal = Task { try await renew(ask) }
        self.renewal = renewal
        defer { self.renewal = nil }
        return try await Self.value(of: renewal)
    }

    /// Whoever gives up waiting ends it for all: it is a problem of network for the others, who ask again.
    private static func value(of renewal: Task<String, Error>) async throws -> String {
        try await withTaskCancellationHandler { try await renewal.value } onCancel: { renewal.cancel() }
    }

    private func renew(_ ask: @Sendable (Data) async throws -> Data) async throws -> String {
        struct Answer: Decodable { var token: String }
        func attempt() async throws -> String {
            let device = credentials.pairing.device
            // Always later than the last one, or the server takes it for a copied request.
            lastDate = max(Int64(Date.now.timeIntervalSince1970 * 1000) + offset, lastDate + 1)
            let body: JSON = [
                "device": .string(device), "at": .number(Double(lastDate)),
                "signature": .string(try credentials.key.sign("token\n\(device)\n\(lastDate)")),
            ]
            return try Wire.decode(Answer.self, from: await ask(Wire.encode(body))).token
        }
        let fresh: String
        do {
            fresh = try await attempt()
        } catch let error as APIError where error.code == .clock {
            // The date of the iPhone is wrong, or an extension has just asked for a token: the server's own date will do.
            guard let now = error.now else { throw error }
            offset = now - Int64(Date.now.timeIntervalSince1970 * 1000)
            fresh = try await attempt()
        }
        token = fresh
        shelf.write(fresh)
        return fresh
    }
}
