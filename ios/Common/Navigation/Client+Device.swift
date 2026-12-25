import SubaCore

extension Client {
    /// This device, as the server knows it.
    var device: Device? { devices.first { $0.id == api.pairing.device } }
}
