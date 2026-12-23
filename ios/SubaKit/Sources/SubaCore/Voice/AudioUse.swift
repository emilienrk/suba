/// What the app does with the sound of the iPhone. One thing at a time.
public enum AudioUse: Sendable {
    case recording, dictation, playback

    /// The microphone stops a sound, but nothing stops the microphone: what is being said would be lost.
    public func gives(wayTo next: AudioUse) -> Bool {
        self == .playback
    }
}
