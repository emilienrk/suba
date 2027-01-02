import PhotosUI
import SubaCore
import SwiftUI

/// Without a client, the app is on its pairing screen, and that is the answer.
extension AppModel: QuickAccess {
    var agents: [AgentEntity] { client?.agents.map { AgentEntity(id: $0.id, name: $0.name) } ?? [] }

    func newConversation(with agent: String?) {
        guard let client, let agent = known(agent)?.id else { return }
        Self.closeSheets()
        router.startConversation(with: agent, client)
    }

    func sendPhoto(to agent: String?) {
        guard let agent = known(agent)?.id else { return }
        router.photoAgent = agent
        guard !router.isChoosingPhotos else { return }
        Self.closeSheets()
        router.isChoosingPhotos = true
    }

    func dictate(to agent: String?) async -> Bool { await SpokenMessage.shared.press(agent: known(agent)?.id) }

    func listenOnScreen(for agent: String?) async { await SpokenMessage.shared.listenOnScreen(agent: known(agent)?.id) }

    /// The default one in the place of one that was deleted: what follows shows who will answer.
    private func known(_ agent: String?) -> Agent? { agent.flatMap { client?.agent($0) } ?? client?.agents.first }

    /// They would stay over the place where the user asked to go.
    private static func closeSheets() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.windowLevel == .normal { window.rootViewController?.dismiss(animated: false) }
        }
    }
}

extension View {
    /// « Envoyer une photo » : they are chosen first, then a new conversation opens with them above its field.
    func startsWithPhotos(_ router: Router, _ client: Client) -> some View { modifier(PhotoStart(router: router, client: client)) }
}

private struct PhotoStart: ViewModifier {
    @Bindable var router: Router
    let client: Client
    @State private var photos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $router.isChoosingPhotos, selection: $photos, maxSelectionCount: 20,
                          matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: photos) {
                guard !photos.isEmpty, let agent = router.photoAgent else { return }
                router.newConversation(with: agent, attaching: photos, client)
                photos = []
            }
    }
}

/// A long touch on the icon of the app. The three lines are in `App-Info.plist`.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { _ = perform(item) }
    }

    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool { perform(item) }

    private func perform(_ item: UIApplicationShortcutItem) -> Bool {
        let app = AppModel.shared
        switch item.type {
        case "conversation": app.newConversation(with: nil)
        case "photo": app.sendPhoto(to: nil)
        case "dictation":
            Task {
                // Not `dictate` first: the app is on its way to the screen, where iOS gives the microphone.
                if SpokenMessage.shared.state == .idle { await app.listenOnScreen(for: nil) } else { _ = await app.dictate(to: nil) }
            }
        default: return false
        }
        return true
    }
}
