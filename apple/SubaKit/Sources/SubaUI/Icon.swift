import SwiftUI

/// Those of the app itself, of the family of its logo. The others are Apple's.
public enum Icon: String {
    case discussions, tasks, files, settings, microphone, plus, send, ghost

    public var image: Image { Image(rawValue, bundle: .module) }

    /// For the eyes only: what it stands in says its name.
    public func sized(_ size: CGFloat) -> some View {
        image.resizable().frame(width: size, height: size).accessibilityHidden(true)
    }
}
