import AppKit
import Observation
import OSLog
import SubaCore

/// Whether this Mac is paired, and what works while it is. Unlike on the iPhone, it stays connected for as long as the app runs, its
/// window closed or not.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    enum Goodbye { case removed, asked }

    /// Null: this Mac is not paired.
    private(set) var client: Client?
    /// Why it is not any more.
    private(set) var goodbye: Goodbye?
    let router = Router()
    /// A link seen before the pairing screen, or while it is there.
    var link: PairingLink?
    var isAlreadyPaired = false

    @ObservationIgnored private let logger = Logger(subsystem: "suba", category: "app")

    static var folder: URL { .applicationSupportDirectory.appending(path: "Suba", directoryHint: .isDirectory) }

    func start() {
        guard client == nil, let credentials = Credentials.load() else { return }
        open(credentials)
    }

    private func open(_ credentials: Credentials) {
        do {
            let client = try Client(credentials, folder: Self.folder, shared: nil)
            self.client = client
            router.chief = { [weak self] in (try? self?.client?.store.conversation($0))?.chief }
            router.comeBack(client)
            client.resume()
            Task { await Voice.shared.sendWaiting(client) }
        } catch {
            logger.error("the database does not open: \(error)")
        }
    }

    func pair(_ link: PairingLink) async throws {
        let credentials = try await API.pair(link, name: Host.current().localizedName ?? "Mac")
        try credentials.save()
        goodbye = nil
        open(credentials)
    }

    /// Everything that came from the server is erased from this Mac.
    func unpair(_ goodbye: Goodbye) async {
        guard let client else { return }
        self.client = nil
        self.goodbye = goodbye
        (router.tab, router.discussions, router.tasks, router.settings, router.coming) = (.discussions, [], [], [], nil)
        await Voice.shared.forget()
        Preferences.forgetServer()
        Credentials.erase()
        await client.erase()
    }

    func open(_ url: URL) {
        if let link = PairingLink(url) {
            if client == nil { self.link = link } else { isAlreadyPaired = true }
        } else {
            router.open(url)
        }
    }
}
