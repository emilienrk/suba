import Foundation

/// What `suba pair` shows: `suba://pair#` and a base64url JSON.
public struct PairingLink: Decodable, Equatable, Sendable {
    public var url: URL
    /// Valid once, for five minutes.
    public var code: String
    /// To send with every request, for a proxy that asks for them.
    public var headers: [String: String]

    /// Null when this is another address.
    public init?(_ link: URL) {
        guard link.scheme == "suba", link.host() == "pair", var text = link.fragment() else { return nil }
        text = text.replacing("-", with: "+").replacing("_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text), let link = try? JSONDecoder().decode(Self.self, from: data),
              ["http", "https"].contains(link.url.scheme) else { return nil }
        self = link
    }
}

/// How to reach a server, once this device is known there.
public struct Pairing: Codable, Equatable, Sendable {
    public var url: URL
    public var headers: [String: String]
    /// The id that the server gave to this device.
    public var device: String

    public init(url: URL, headers: [String: String], device: String) {
        self.url = url
        self.headers = headers
        self.device = device
    }
}
