import SwiftUI

public enum Touch {
    /// The least that a control takes, and a symbol in it: a finger is larger than a pointer.
    #if os(macOS)
    public static let size: CGFloat = 30, symbol: CGFloat = 14
    #else
    public static let size: CGFloat = 44, symbol: CGFloat = 17
    #endif
}
