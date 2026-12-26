import Foundation

/// A server started by `uv run python -m tests.trial`, with its fake agents. A simulator sees the files of the Mac, so the
/// tests of the app use it like those of the package.
public struct TrialServer: Sendable {
    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    public let port: UInt16
    /// Its `/private/tmp/suba-xxxx`.
    public let folder: URL

    public init(port: UInt16, folder: URL) {
        self.port = port
        self.folder = folder
    }

    /// The one that `SUBA_TRIAL_PORT` and `SUBA_TRIAL_FOLDER` give, as xcodebuild passes them: `TEST_RUNNER_SUBA_TRIAL_PORT=…`.
    public init(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard let port = environment["SUBA_TRIAL_PORT"].flatMap(UInt16.init), let folder = environment["SUBA_TRIAL_FOLDER"] else {
            throw Problem(description: "SUBA_TRIAL_PORT and SUBA_TRIAL_FOLDER are not set")
        }
        self.init(port: port, folder: URL(filePath: folder))
    }

    public var database: URL { folder.appending(path: "suba/data.db") }

    /// A new `suba://pair` link, by another address if one is given, such as a `Proxy`'s.
    public func link(port: UInt16? = nil, headers: [String: String] = [:]) throws -> URL {
        guard let code = try ask(["op": "pair"])["code"] as? String else { throw Problem(description: "no pairing code") }
        return try Self.link(url: "http://127.0.0.1:\(port ?? self.port)", code: code, headers: headers)
    }

    public static func link(url: String, code: String, headers: [String: String] = [:]) throws -> URL {
        let json = try JSONSerialization.data(withJSONObject: ["url": url, "code": code, "headers": headers])
        let text = json.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        return URL(string: "suba://pair#\(text)")!
    }

    /// How a fake agent behaves: `ok`, `quota`, `slow`, `steer`, `crash`, `logged-out`…
    public func set(mode: String, of agent: String = "claude") throws {
        try Data(mode.utf8).write(to: folder.appending(path: "fakes/\(agent).mode"))
    }

    /// Ends the work of the agent that was told `HOLD name`.
    public func release(_ name: String) throws {
        try Data().write(to: folder.appending(path: "fakes/\(name).released"))
    }

    /// What the fake agents do for these words, instead of saying them again.
    public func set(script: [String: String]) throws {
        try JSONSerialization.data(withJSONObject: script).write(to: folder.appending(path: "fakes/script.json"))
    }

    /// One line of JSON each way, on the local socket.
    private func ask(_ question: [String: String]) throws -> [String: Any] {
        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(handle) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = folder.appending(path: "suba/daemon.sock").path(percentEncoded: false)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(handle, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw Problem(description: "no trial server at \(path)") }
        let line = try JSONSerialization.data(withJSONObject: question) + Data("\n".utf8)
        _ = line.withUnsafeBytes { send(handle, $0.baseAddress, $0.count, 0) }
        var answer = Data(), byte: UInt8 = 0
        while recv(handle, &byte, 1, 0) == 1, byte != UInt8(ascii: "\n") { answer.append(byte) }
        return try JSONSerialization.jsonObject(with: answer) as? [String: Any] ?? [:]
    }
}

#if os(macOS)
/// A trial server of our own, for as long as this object lives.
public final class LaunchedServer: Sendable {
    public let server: TrialServer
    private let process: Process

    /// `folder` is `server/`, in the repository.
    public init(repository folder: URL) async throws {
        let process = Process(), output = Pipe(), port = Self.freePort()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["uv", "run", "python", "-m", "tests.trial", String(port)]
        process.currentDirectoryURL = folder
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
        self.process = process
        for try await line in output.fileHandleForReading.bytes.lines {
            if let home = line.firstMatch(of: /with its files in (.+)\/suba$/)?.1 {
                server = TrialServer(port: port, folder: URL(filePath: String(home)))
                return
            }
        }
        throw TrialServer.Problem(description: "the trial server did not start: is uv installed?")
    }

    deinit {
        process.terminate()
    }

    private static func freePort() -> UInt16 {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(handle) }
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(handle, $0, size)
                _ = getsockname(handle, $0, &size)
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }
}
#endif
