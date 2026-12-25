import SubaCore

/// Who has the sound, among the parts of the app. A Mac has no audio session: it mixes all of its apps, and a call takes nothing away.
@MainActor
final class AudioDesk {
    enum Event {
        /// Another part of the app took the sound.
        case taken
        case returned, headphonesLeft
    }

    private var holder: (use: AudioUse, tell: (Event) -> Void)?

    /// `busy`: another part of the app has the microphone.
    func take(_ use: AudioUse, _ tell: @escaping (Event) -> Void) async throws {
        if let holder, holder.use != use {
            guard holder.use.gives(wayTo: use) else { throw VoiceError.busy }
            holder.tell(.taken)
        }
        holder = (use, tell)
    }

    func leave(_ use: AudioUse) {
        if holder?.use == use { holder = nil }
    }
}
