import CryptoKit
import Foundation

/// The key that says who this device is. It is made in the Secure Enclave and never leaves it. Where there is none, such as
/// in some simulators and on a Mac that runs the tests, a key in the keychain takes its place.
public enum DeviceKey: Sendable {
    case enclave(SecureEnclave.P256.Signing.PrivateKey)
    case software(P256.Signing.PrivateKey)

    /// A new one.
    public init() {
        self = (try? Self.inEnclave()) ?? .software(P256.Signing.PrivateKey())
    }

    private static func inEnclave() throws -> DeviceKey? {
        // After the first unlock, for what happens on a locked iPhone: a share, an answer from a notification.
        guard SecureEnclave.isAvailable, let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil) else { return nil }
        return .enclave(try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
    }

    /// In base64, as the server expects it.
    var publicKey: String {
        switch self {
        case .enclave(let key): key.publicKey.x963Representation.base64EncodedString()
        case .software(let key): key.publicKey.x963Representation.base64EncodedString()
        }
    }

    func sign(_ text: String) throws -> String {
        switch self {
        case .enclave(let key): try key.signature(for: Data(text.utf8)).rawRepresentation.base64EncodedString()
        case .software(let key): try key.signature(for: Data(text.utf8)).rawRepresentation.base64EncodedString()
        }
    }
}

extension DeviceKey: Codable {
    private enum CodingKeys: CodingKey { case enclave, software }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let data = try container.decodeIfPresent(Data.self, forKey: .enclave) {  // encrypted by the enclave
            self = .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data))
        } else {
            self = .software(try P256.Signing.PrivateKey(rawRepresentation: container.decode(Data.self, forKey: .software)))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .enclave(let key): try container.encode(key.dataRepresentation, forKey: .enclave)
        case .software(let key): try container.encode(key.rawRepresentation, forKey: .software)
        }
    }
}
