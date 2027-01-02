import Foundation
import Synchronization

/// The server's API. `Routes.swift` has a function for each route.
///
/// A refusal is thrown as an `APIError`, and a problem of network as a `URLError`.
public final class API: Sendable {
    public let pairing: Pairing
    private let access: Access
    private let session: URLSession
    private let isClosed = Mutex(false)

    /// The token is shared with the extensions.
    public convenience init(_ credentials: Credentials) {
        self.init(credentials, shelf: .keychain(of: credentials.pairing.device))
    }

    init(_ credentials: Credentials, shelf: Access.Shelf) {
        pairing = credentials.pairing
        access = Access(credentials, shelf: shelf)
        session = URLSession(configuration: Self.configuration)
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral  // nothing of what the server says stays in a cache
        configuration.timeoutIntervalForRequest = 25
        configuration.httpShouldSetCookies = false
        return configuration
    }

    /// The requests that are under way fail, and so do those to come. The session is not invalidated: a screen, or a token that
    /// is being renewed, may still ask for something, and `URLSession` would stop the app.
    func close() async {
        isClosed.withLock { $0 = true }
        for task in await session.allTasks { task.cancel() }
    }

    private func checkOpen() throws {
        if isClosed.withLock({ $0 }) { throw URLError(.cancelled) }
    }

    // MARK: Requests

    enum Method: String { case get = "GET", post = "POST", patch = "PATCH", put = "PUT", delete = "DELETE" }

    /// `path` is already escaped where it has to be. A query without a value is left out.
    func call(
        _ method: Method, _ path: String, query: KeyValuePairs<String, String?> = [:], content: Data? = nil,
        type: String = "application/json", timeout: TimeInterval? = nil
    ) async throws -> Data {
        var request = Self.request(pairing.url, pairing.headers, method, path, query)
        if let timeout { request.timeoutInterval = timeout }
        if let content {
            request.httpBody = content
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        return try await authorized(request) { try await Self.answer(to: $0, session: self.session) }
    }

    func call(_ method: Method, _ path: String, body: some Encodable, timeout: TimeInterval? = nil) async throws -> Data {
        try await call(method, path, content: Wire.encode(body), timeout: timeout)
    }

    func get<Answer: Decodable>(_ path: String, query: KeyValuePairs<String, String?> = [:]) async throws -> Answer {
        try Wire.decode(from: await call(.get, path, query: query))
    }

    /// Runs `request` with a token, and once more with a new one if the server refuses it.
    private func authorized<Answer: Sendable>(
        _ request: URLRequest, _ run: (URLRequest) async throws -> Answer
    ) async throws -> Answer {
        let token = try await token()
        try checkOpen()
        do {
            return try await run(request.with(token: token))
        } catch let error as APIError where error.code == .unauthorized {
            let fresh = try await self.token(insteadOf: token)
            try checkOpen()
            return try await run(request.with(token: fresh))
        }
    }

    private func token(insteadOf refused: String? = nil) async throws -> String {
        try await access.token(insteadOf: refused) { [self] body in
            try checkOpen()
            var request = Self.request(pairing.url, pairing.headers, .post, "/token")
            request.httpBody = body
            return try await Self.answer(to: request, session: session)
        }
    }

    private static func request(
        _ url: URL, _ headers: [String: String], _ method: Method, _ path: String, _ query: KeyValuePairs<String, String?> = [:]
    ) -> URLRequest {
        var url = URL(string: url.absoluteString + "/v1" + path) ?? url
        let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        if !items.isEmpty { url.append(queryItems: items) }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    private static func answer(to request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try check(response, data)
        return data
    }

    private static func check(_ response: URLResponse, _ body: @autoclosure () -> Data, isJSON: Bool = true) throws {
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard 200..<300 ~= response.statusCode else { throw APIError(status: response.statusCode, body: body()) }
        // A page to sign in, where we expected our server.
        if isJSON, response.mimeType != "application/json" { throw APIError(status: response.statusCode, body: body()) }
    }

    // MARK: Pairing

    /// Makes this device known to the server.
    public static func pair(_ link: PairingLink, name: String) async throws -> Credentials {
        struct Answer: Decodable { var device: String }
        let session = URLSession(configuration: configuration), key = DeviceKey()
        defer { session.finishTasksAndInvalidate() }
        var request = request(link.url, link.headers, .post, "/pair")
        request.timeoutInterval = 12  // someone waits in front of the screen
        request.httpBody = try Wire.encode([
            "code": link.code, "name": name, "key": key.publicKey, "signature": try key.sign(link.code),
        ])
        let answer = try Wire.decode(Answer.self, from: await answer(to: request, session: session))
        return Credentials(pairing: Pairing(url: link.url, headers: link.headers, device: answer.device), key: key)
    }

    // MARK: What is not JSON

    /// The events since a revision, which stay open. `silence` is how long it may say nothing before it counts as dead.
    func stream(epoch: String, after: Int, silence: TimeInterval) async throws -> URLSession.AsyncBytes {
        var request = Self.request(pairing.url, pairing.headers, .get, "/stream", ["epoch": epoch, "after": String(after)])
        request.timeoutInterval = silence  // URLSession counts it from the last byte
        return try await authorized(request) { request in
            let (bytes, response) = try await session.bytes(for: request)
            if (response as? HTTPURLResponse)?.statusCode != 200 || response.mimeType != "text/event-stream" {
                var body = Data()
                for try await byte in bytes.prefix(2_000) { body.append(byte) }
                try Self.check(response, body)
                throw APIError(code: .intercepted, message: "not a stream", status: 200)
            }
            return bytes
        }
    }

    /// Downloads a file, a preview or a sound into a temporary file, for the caller to move. `progress` goes from 0 to 1.
    func download(_ path: String, timeout: TimeInterval? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        var request = Self.request(pairing.url, pairing.headers, .get, path)
        if let timeout { request.timeoutInterval = timeout }
        return try await authorized(request) { request in
            let (file, response) = try await session.download(for: request, delegate: progress.map(DownloadFollower.init))
            try Self.check(response, (try? Data(contentsOf: file)) ?? Data(), isJSON: false)
            return file
        }
    }

    /// A request with its token, for a session in the background: the body has to be in a file there.
    func backgroundRequest(_ method: Method, _ path: String) async throws -> URLRequest {
        var request = Self.request(pairing.url, pairing.headers, method, path).with(token: try await token())
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// To send a part of a file: its key takes the place of a token.
    public func uploadRequest(file: String, part: Int, key: String) -> URLRequest {
        var request = Self.request(pairing.url, pairing.headers, .put, "/files/\(file)/parts/\(part)")
        request.setValue(key, forHTTPHeaderField: "Upload-Key")
        return request
    }

    /// The answer of a request that another session ran.
    static func check(_ response: URLResponse?, body: Data) throws {
        guard let response else { throw URLError(.badServerResponse) }
        try check(response, body)
    }
}

extension URLRequest {
    fileprivate func with(token: String) -> URLRequest {
        var request = self
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}
