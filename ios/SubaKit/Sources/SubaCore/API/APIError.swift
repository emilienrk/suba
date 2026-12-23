import Foundation

/// The server refused, and `code` says why. The app shows its own words for each one.
public struct APIError: Error, Equatable, Sendable {
    public enum Code: String, Word {
        case invalid, clock, unauthorized, signature, expired, conflict, busy, unavailable, unreachable, unknown
        case unknownDevice = "unknown_device"
        case notFound = "not_found"
        case tooLarge = "too_large"
        case noSpace = "no_space"
        /// Not from our server: something in front of it, such as Cloudflare, answered in its place.
        case intercepted
    }

    public var code: Code
    /// In English, for the log and for `invalid`.
    public var message: String
    public var status: Int
    /// The server's clock, in milliseconds, with `clock`.
    public var now: Int64?

    init(code: Code, message: String, status: Int, now: Int64? = nil) {
        self.code = code
        self.message = message
        self.status = status
        self.now = now
    }

    init(status: Int, body: Data) {
        struct Answer: Decodable {
            struct Problem: Decodable {
                var code: Code
                var message: String
                var now: Int64?
            }
            var error: Problem
        }
        if let problem = try? Wire.decode(Answer.self, from: body).error {
            self.init(code: problem.code, message: problem.message, status: status, now: problem.now)
        } else {
            self.init(code: .intercepted, message: String(decoding: body.prefix(200), as: UTF8.self), status: status)
        }
    }
}

extension Error {
    /// The same request may well pass later: the network, or a server that is down. Anything else needs the user.
    public var isPassing: Bool {
        guard let error = self as? APIError else { return self is URLError }
        return switch error.code {
        case .intercepted: true  // our server has not seen the request
        case .noSpace, .unavailable: false
        default: error.status >= 500
        }
    }
}
