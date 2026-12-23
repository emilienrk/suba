import AVFAudio
import Observation
import SubaCore

/// Everything that listens or speaks. There is one, because there is one microphone: the screens and the Action button share it.
@MainActor @Observable
final class Voice {
    static let shared = Voice()
    /// The voice notes that have not left.
    static var folder: URL { .applicationSupportDirectory.appending(path: "Voice", directoryHint: .isDirectory) }
    static var spokenFolder: URL { .applicationSupportDirectory.appending(path: "Spoken", directoryHint: .isDirectory) }

    let recorder: VoiceRecorder
    /// Of the Action button, when it cannot write. Apart: the notes of `recorder` belong to conversations that exist.
    let spoken: VoiceRecorder
    let dictation: Dictation
    let player: VoicePlayer

    private init() {
        let desk = AudioDesk()
        recorder = VoiceRecorder(desk: desk, folder: Self.folder)
        spoken = VoiceRecorder(desk: desk, folder: Self.spokenFolder)
        dictation = Dictation(desk: desk)
        player = VoicePlayer(desk: desk)
    }

    /// A voice note left in the middle, whose conversation does not exist yet: nothing else can show it. See `asksForLostVoice`.
    struct Lost: Equatable {
        let recording: Recordings.Recording
        let seconds: Double
    }

    var lost: Lost?

    /// At launch: the notes that the user sent, and that the app did not have the time to hand over when it died.
    func sendWaiting(_ client: Client) async {
        for note in await recorder.leaving() where (try? client.send(note)) != nil { note.discard() }
        await lookForLost(client)
    }

    /// Everywhere, or in a conversation that has just left the screen.
    func lookForLost(in conversation: String? = nil, _ client: Client) async {
        let found = await recorder.half { recording in
            guard recording.conversation == conversation ?? recording.conversation,
                let thread = try? client.store.thread(recording.conversation) else { return false }
            return thread.conversation == nil
        }
        if let found { lost = Lost(recording: found.0, seconds: found.seconds) }
    }

    /// It is kept if it cannot leave.
    func send(_ lost: Lost, _ client: Client) async throws {
        guard let note = try await recorder.note(of: lost.recording) else { return }
        try client.send(note)
        note.discard()
    }

    func forget() async {
        lost = nil
        player.forget()
        dictation.cancel()
        await recorder.forget()
        await spoken.forget()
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
