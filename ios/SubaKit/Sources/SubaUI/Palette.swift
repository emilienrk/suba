import SwiftUI

/// The colors of the mockup, for both themes. They live in the asset catalog.
public enum Palette {
    public static let background = Color("background", bundle: .module)
    public static let text = Color("text", bundle: .module)
    public static let muted = Color("muted", bundle: .module)
    public static let card = Color("card", bundle: .module)
    public static let field = Color("field", bundle: .module)
    public static let line = Color("line", bundle: .module)
    public static let accent = Color("accent", bundle: .module)
    /// `accent` is too dark to be read as text on the dark theme.
    public static let link = Color("link", bundle: .module)
    public static let live = Color("live", bundle: .module)
    public static let danger = Color("danger", bundle: .module)
    public static let incognito = Color("incognito", bundle: .module)

    static let codeKeyword = Color("codeKeyword", bundle: .module)
    static let codeString = Color("codeString", bundle: .module)
    static let codeNumber = Color("codeNumber", bundle: .module)
    static let codeName = Color("codeName", bundle: .module)
}
