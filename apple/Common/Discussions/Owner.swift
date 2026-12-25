import LocalAuthentication

/// Face ID, or the code of the device.
enum Owner {
    static func confirm(_ reason: String) async throws -> Bool {
        try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: phrase(reason))
    }
}
