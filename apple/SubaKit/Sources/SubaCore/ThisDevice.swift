/// What the app calls the device that it runs on, in the middle of a sentence.
public enum ThisDevice {
    #if os(macOS)
    public static let name = "Mac", this = "ce Mac", yours = "ton Mac", the = "le Mac"
    #else
    public static let name = "iPhone", this = "cet iPhone", yours = "ton iPhone", the = "l’iPhone"
    #endif
}
