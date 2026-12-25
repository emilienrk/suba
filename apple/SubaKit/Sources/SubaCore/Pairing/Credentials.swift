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
        #if os(macOS)
        // Without it, a Mac takes its old keychain, which ignores the group and may ask for a password. The tests are not signed,
        // and have no group.
        if group != nil { query[kSecUseDataProtectionKeychain] = true }
        #endif
        return query
    }

    #if DEBUG && os(macOS)
    /// A trial of the Mac app is signed for nobody, and must not reach what the real one keeps: its secrets are files.
    private static let trial = ProcessInfo.processInfo.environment["SUBA_TRIAL_HOME"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    #endif

    static func read(_ name: String) -> Data? {
        #if DEBUG && os(macOS)
        if let trial { return try? Data(contentsOf: trial.appending(path: name)) }
        #endif
        var query = query(name), result: CFTypeRef?
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func write(_ name: String, _ data: Data) throws {
        #if DEBUG && os(macOS)
        if let trial { return try data.write(to: trial.appending(path: name)) }
        #endif
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(name) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(name).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func delete(_ name: String) {
        #if DEBUG && os(macOS)
        if let trial { try? FileManager.default.removeItem(at: trial.appending(path: name)); return }
        #endif
        SecItemDelete(query(name) as CFDictionary)
    }
}
