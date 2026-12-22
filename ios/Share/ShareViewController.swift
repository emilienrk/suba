import SubaCore
import SubaUI
import SwiftUI
import UIKit

/// « Envoyer à un agent », in the share sheet of the other apps. Comes in A5.
final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        extensionContext?.completeRequest(returningItems: nil)
    }
}
