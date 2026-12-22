import Foundation
import Security

/// What opens the server: kept in the keychain that the app shares with its extensions, readable after the first unlock, and
/// never copied to another device.
public struct Credentials: Codable, Sendable {
    public var pairing: Pairing
    public var key: DeviceKey

    public init(pairing: Pairing, key: DeviceKey) {
        self.pairing = pairing
        self.key = key
    }

    public static func load() -> Credentials? {
        Keychain.read("credentials").flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    public func save() throws {
        try Keychain.write("credentials", JSONEncoder().encode(self))
    }

    public static func erase() {
        Keychain.delete("credentials")
        Keychain.delete("token")
    }
}

public struct KeychainError: Error {
    public let status: OSStatus
}

enum Keychain {
    /// Set by the Info.plist of each target: the group depends on the team that signs.
    private static let group = Bundle.main.object(forInfoDictionaryKey: "SubaKeychainGroup") as? String

    private static func query(_ name: String) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "suba", kSecAttrAccount: name]
        if let group { query[kSecAttrAccessGroup] = group }
        return query
    }

    static func read(_ name: String) -> Data? {
        var query = query(name), result: CFTypeRef?
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func write(_ name: String, _ data: Data) throws {
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(name) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(name).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func delete(_ name: String) {
        SecItemDelete(query(name) as CFDictionary)
    }
}
