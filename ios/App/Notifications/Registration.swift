import Observation
import SubaCore
import UserNotifications

/// Gives Apple's token to the server, again if the server lost it: Apple told it that nobody had it any more.
@MainActor @Observable
final class Registration {
    var token: Data?

    @ObservationIgnored private let client: Client
    @ObservationIgnored private var follower: Task<Void, Never>?

    /// What the server was last told.
    private static let sent = "push"

    init(_ client: Client) {
        self.client = client
        follower = Task { [weak self] in
            for await (token, isConnected, isKnown) in Observations({ [weak self] in (self?.token, client.isConnected, client.device?.push) }) {
                guard let token, isConnected, let isKnown else { continue }
                await self?.send(token, isKnown: isKnown)
            }
        }
    }

    func close() {
        follower?.cancel()
        UserDefaults.standard.removeObject(forKey: Self.sent)
    }

    private func send(_ token: Data, isKnown: Bool) async {
        let push = DeviceChanges.Push(token: token.map { String(format: "%02x", $0) }.joined(), environment: Self.environment)
        let words = "\(push.token) \(push.environment) \(client.api.pairing.device)"
        guard !isKnown || UserDefaults.standard.string(forKey: Self.sent) != words else { return }
        guard (try? await client.api.changeDevice(client.api.pairing.device, DeviceChanges(push: push))) != nil else { return }
        UserDefaults.standard.set(words, forKey: Self.sent)
    }

    private static var environment: DeviceChanges.Push.Environment {
        #if targetEnvironment(simulator)
        .development  // signed for nobody
        #else
        .init(profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) })
        #endif
    }

    /// iOS asks only once, so not before the user has something to expect.
    static func askPermission() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }
}

extension Client {
    /// This iPhone, as the server knows it.
    var device: Device? { devices.first { $0.id == api.pairing.device } }
}
