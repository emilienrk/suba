import AVFAudio
import Observation
import SubaCore

/// Writes what is said, while it is said. The sound is neither kept nor sent.
@MainActor @Observable
final class Dictation {
    enum State {
        case idle
        /// The microphone is opening. The first time, the model is downloaded before that: see `download`.
        case starting
        case listening
        /// The microphone is closed, and the last words are being written.
        case finishing
    }

    private(set) var state = State.idle
    /// It stays after the end, until the next dictation.
    private(set) var text = DictatedText()
    /// How loud the voice is, between 0 and 1.
    private(set) var height = 0.0
    private(set) var download: Progress?
    /// Why it stopped by itself. What was written is still there.
    private(set) var error: (any Error)?

    /// Then it stops, and waits for the user.
    nonisolated static let limit = TrialVoice.limit ?? .seconds(300)

    @ObservationIgnored private let desk: AudioDesk
    @ObservationIgnored private var opening: Task<Void, any Error>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var limiting: Task<Void, Never>?
    @ObservationIgnored private var microphone: Microphone?
    @ObservationIgnored private var trial: TrialVoice?

    init(desk: AudioDesk) {
        self.desk = desk
    }

    /// True when `start` has nothing to ask, and nothing to download. Even when it can only say `Unavailable`.
    static func isReady(_ language: Locale) async -> Bool {
        if TrialVoice.words != nil { return true }
        guard AVAudioApplication.shared.recordPermission == .granted else { return false }
        return await Transcriber.readiness(language) != .needsModel
    }

    /// Throws a `VoiceError`, a `CancellationError` after `cancel`, or `Transcriber.Unavailable`: record a voice note instead.
    func start(language: Locale = .current, words: [String] = []) async throws {
        guard state == .idle else { throw VoiceError.busy }
        (state, text, error) = (.starting, DictatedText(), nil)
        let opening = Task {
            if let words = TrialVoice.words {
                let trial = TrialVoice(words)
                self.trial = trial
                listen(to: trial.text)
                height = UserDefaults.standard.double(forKey: "loud")  // `-loud 0.8`: how loud these words are
                return
            }
            let transcriber = try await Transcriber(language: language, words: words)
            _ = try await Voice.allowMicrophone()
            if await Transcriber.readiness(language) == .needsModel {
                try await transcriber.prepare { progress in Task { @MainActor in self.download = progress } }
                download = nil
            }
            try Task.checkCancellation()
            try await desk.take(.dictation) { event in if case .taken = event { self.close() } }
            try Task.checkCancellation()
            let microphone = Microphone()
            try await microphone.open()
            self.microphone = microphone
            listen(to: transcriber.text(of: microphone.sound))
            following = Task { for await moment in microphone.moments { height = moment.height } }
        }
        self.opening = opening
        do {
            try await opening.value
        } catch {
            guard !opening.isCancelled else { throw CancellationError() }  // another one may have begun
            desk.leave(.dictation)
            (state, download) = (.idle, nil)
            throw error
        }
    }

    /// Once the last words are written.
    func stop() async -> String {
        _ = try? await opening?.value
        close()
        await writing?.value
        return text.text
    }

    func cancel() {
        opening?.cancel()
        writing?.cancel()
        close()
        desk.leave(.dictation)  // it may still be opening
        (state, text, download) = (.idle, DictatedText(), nil)
    }

    private func listen(to text: AsyncThrowingStream<DictatedText, any Error>) {
        state = .listening
        write(text)
        limiting = Task { if (try? await Task.sleep(for: Self.limit)) != nil { close() } }
    }

    private func write(_ states: AsyncThrowingStream<DictatedText, any Error>) {
        writing = Task {
            do {
                for try await state in states where !Task.isCancelled { text = state }
            } catch {
                if !Task.isCancelled { self.error = error }
            }
            guard !Task.isCancelled else { return }
            close()
            state = .idle
        }
    }

    /// The end of the sound makes the transcriber finish, and with it `writing`.
    private func close() {
        guard state == .listening else { return }
        microphone?.close()
        trial?.close()
        limiting?.cancel()
        following?.cancel()
        (state, microphone, height) = (.finishing, nil, 0)
        desk.leave(.dictation)
    }
}
