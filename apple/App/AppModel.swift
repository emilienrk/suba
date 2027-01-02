import Observation
import OSLog
import SubaCore
import SwiftUI
import WidgetKit

/// Whether this iPhone is paired, and what works while it is.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    enum Goodbye { case removed, asked }

    /// Null: this iPhone is not paired.
    private(set) var client: Client?
    /// Why it is not any more.
    private(set) var goodbye: Goodbye?
    let router = Router()
    /// A link seen before the pairing screen, or while it is there.
    var link: PairingLink?
    var isAlreadyPaired = false

    /// How many things are being done with the server while the app may not be on the screen. See `wake`.
    @ObservationIgnored var awake = 0
    /// How many of them are for a shortcut, which may take longer. See `waitAwake`.
    @ObservationIgnored var waiting = 0
    @ObservationIgnored private var leftAt: Date?
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let logger = Logger(subsystem: "suba", category: "app")

    static var folder: URL { .applicationSupportDirectory.appending(path: "Suba", directoryHint: .isDirectory) }

    /// At launch, and again when the app opens: before the first unlock of the iPhone, the keychain does not answer.
    func start() {
        // For the tests: as on a new iPhone.
        if UserDefaults.standard.bool(forKey: "unpair"), client == nil {
            Credentials.erase()
            Preferences.forgetServer()
            for folder in [Self.folder, Voice.folder, Voice.spokenFolder] { try? FileManager.default.removeItem(at: folder) }
        }
        guard client == nil, let credentials = Credentials.load() else { return }
        open(credentials)
    }

    private func open(_ credentials: Credentials) {
        do {
            client = try Client(credentials, folder: Self.folder, shared: .group)
            router.chief = { [weak self] in (try? self?.client?.store.conversation($0))?.chief }
            SpokenMessage.shared.recover()
            if let client { router.comeBack(client) }
            if let client { Task { await Voice.shared.sendWaiting(client) } }
        } catch {
            logger.error("the database does not open: \(error)")
        }
    }

    func pair(_ link: PairingLink) async throws {
        let credentials = try await API.pair(link, name: UIDevice.current.name)
        try credentials.save()
        goodbye = nil
        open(credentials)
        client?.resume()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Everything that came from the server is erased from this iPhone.
    func unpair(_ goodbye: Goodbye) async {
        guard let client else { return }
        self.client = nil
        self.goodbye = goodbye
        (router.tab, router.discussions, router.tasks, router.settings, router.coming) = (.discussions, [], [], [], nil)
        await SpokenMessage.shared.cancel()
        await Voice.shared.forget()
        Preferences.forgetServer()
        Credentials.erase()
        await client.erase()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func open(_ url: URL) {
        if let link = PairingLink(url) {
            if client == nil { self.link = link } else { isAlreadyPaired = true }
        } else {
            router.open(url)
        }
    }

    func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            start()
            client?.resume()
            if let client, let leftAt { router.startAgain(client, after: Date.now.timeIntervalSince(leftAt)) }
            leftAt = nil
        case .background:
            leftAt = .now
            guard let client, awake == 0 else { return }  // `wake` pauses it at its end
            // Long enough to hand the outbox over to iOS.
            background = UIApplication.shared.beginBackgroundTask { self.endBackground() }
            Task {
                // Started by a button of a notification, the app says that it is in the background just before `wake` begins.
                if awake == 0 { await client.pause() }
                Notifications.shared.outside?.drawWidget()
                endBackground()
            }
        default: break
        }
    }

    private func endBackground() {
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}
