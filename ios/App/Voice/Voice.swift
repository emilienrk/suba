import AVFAudio
import SubaCore

/// Everything that listens or speaks. There is one, because there is one microphone: the screens and the Action button share it.
@MainActor
final class Voice {
    static let shared = Voice()
    /// The voice notes that have not left.
    static var folder: URL { .applicationSupportDirectory.appending(path: "Voice", directoryHint: .isDirectory) }

    let recorder: VoiceRecorder
    let dictation: Dictation
    let player: VoicePlayer

    private init() {
        let desk = AudioDesk()
        recorder = VoiceRecorder(desk: desk, folder: Self.folder)
        dictation = Dictation(desk: desk)
        player = VoicePlayer(desk: desk)
    }

    /// At launch: the notes that the app did not have the time to send when it died.
    func sendWaiting(_ client: Client) async {
        for note in await recorder.waiting() where (try? client.send(note)) != nil { note.discard() }
    }

    func forget() async {
        player.forget()
        dictation.cancel()
        await recorder.forget()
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
