import SwiftUI
import UIKit

/// « Envoyer à un agent », in the share sheet of the other apps.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel()
        let host = UIHostingController(rootView: ShareScreen(model: model) { [weak self] isSent in self?.end(isSent) })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        model?.read(extensionContext?.inputItems as? [NSExtensionItem] ?? [])
    }

    private func end(_ isSent: Bool) {
        if isSent {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }
}
