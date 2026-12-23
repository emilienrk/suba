import AVFAudio
import SubaCore

/// Everything that listens or speaks. There is one, because there is one microphone: the screens and the Action button share it.
@MainActor
final class Voice {
    static let shared = Voice()

    let recorder: VoiceRecorder
    /// Of the Action button, when it cannot write. Apart: the notes of `recorder` belong to conversations that exist.
    let spoken: VoiceRecorder
    let dictation: Dictation
    let player: VoicePlayer

    private init() {
        let desk = AudioDesk()
        recorder = VoiceRecorder(desk: desk, folder: .applicationSupportDirectory.appending(path: "Voice", directoryHint: .isDirectory))
        spoken = VoiceRecorder(desk: desk, folder: .applicationSupportDirectory.appending(path: "Spoken", directoryHint: .isDirectory))
        dictation = Dictation(desk: desk)
        player = VoicePlayer(desk: desk)
    }

    /// True when the user has just been asked, and said yes.
    static func allowMicrophone() async throws -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return false
        case .undetermined where await AVAudioApplication.requestRecordPermission(): return true
        default: throw VoiceError.notAllowed
        }
    }
}

enum VoiceError: Error {
    /// The user has just allowed the microphone: the finger is not on the button any more.
    case justAllowed
    /// Refused in the settings of iOS.
    case notAllowed
    /// The microphone is in use, here or by a call.
    case busy
    case failed
}
