import Foundation
import Observation
import SubaCore
import SubaUI
import SwiftUI

/// What the microphone does in a conversation, behind `MicrophoneButton` and `RecordingBar`.
@MainActor @Observable
final class VoiceInput {
    /// To be shown for a moment.
    enum Notice: Equatable {
        /// Nothing was recorded: the touch was too short, or iOS asked for the microphone meanwhile.
        case holdToRecord
        /// With a way to the settings of iOS.
        case microphoneRefused
        /// This iPhone cannot dictate in this language: a voice note goes instead.
        case dictationUnavailable
        case busy, failed
        /// Incognito: nothing is kept of a voice note that has not left, but its words when this iPhone wrote them down.
        case failedIncognito, lost, leftAsWords
    }

    var gesture = VoiceGesture()
    var notice: Notice?
    /// A voice note is over, and its words are being written: it leaves right after.
    private(set) var isWriting = false
    private(set) var isDictating = false

    /// In the settings: "langue de la dictée".
    @ObservationIgnored var language = Locale.current
    /// Those of `Vocabulary`.
    @ObservationIgnored var words: [String] = []
    @ObservationIgnored private let conversation: String
    @ObservationIgnored private let isIncognito: Bool
    @ObservationIgnored private let send: @MainActor (VoiceNote) async throws -> Void
    @ObservationIgnored private let voice = Voice.shared
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var restoring: Task<Void, Never>?
    @ObservationIgnored private let first: () -> Conversation.Choice?

    /// `first` is who answers, while the conversation does not exist. `send` copies the note where it waits to leave. The original
    /// is then erased, or kept if it throws: see `VoiceRecorder.leaving`.
    init(
        conversation: String, isIncognito: Bool = false, first: @escaping () -> Conversation.Choice? = { nil },
        send: @escaping @MainActor (VoiceNote) async throws -> Void
    ) {
        self.conversation = conversation
        self.isIncognito = isIncognito
        self.first = first
        self.send = send
    }

    var isIdle: Bool { gesture.phase == .idle && !isDictating && !isWriting }

    /// How loud the voice is, between 0 and 1.
    var height: Double { isDictating ? voice.dictation.height : voice.recorder.heights.last ?? 0 }
    var seconds: Double { voice.recorder.seconds }
    var heights: [Double] { voice.recorder.heights }

    var state: RecordingBar.State {
        switch voice.recorder.state {
        case .idle, .starting: .starting
        case .recording: .recording
        case .paused: .paused
        }
    }

    // MARK: The button and the bar

    /// `field` receives what is dictated, after what the user has already typed.
    func perform(_ outcome: VoiceGesture.Outcome, field: Binding<String>) {
        notice = nil
        switch outcome {
        case .dictate:
            Task {
                if isDictating { return _ = await voice.dictation.stop() }
                await dictate(in: field)
                guard notice == .dictationUnavailable else { return }
                gesture.startLocked()
                await record()
            }
        case .start: Task { await record() }
        case .lock: break
        case .cancel: voice.recorder.cancel()
        case .send: sending = Task { await finish(field) }
        }
    }

    func perform(_ action: RecordingBar.Action) {
        switch action {
        case .cancel:
            gesture.end()
            voice.recorder.cancel()
        case .pause: voice.recorder.pause()
        case .resume: Task { await attempt { try await voice.recorder.resume() } }
        }
    }

    /// The conversation shows: a voice note that was left here in the middle is in its bar again, in pause.
    func open() {
        guard !isIncognito else { return }
        restoring = Task {
            // The conversation that was on the screen before may still have the microphone.
            for await isFree in Observations({ [self] in gesture.phase == .idle && voice.recorder.state == .idle }) where isFree {
                if await voice.recorder.restore(in: conversation) { gesture.startLocked() }
                return
            }
        }
    }

    /// The conversation leaves the screen. What was dictated stays in the field, and what was being recorded waits on this iPhone:
    /// half a sentence does not go alone to an agent that can act.
    func close() async {
        restoring?.cancel()
        if gesture.isRecording {
            if isIncognito { voice.recorder.cancel() } else { voice.recorder.leave() }
        }
        gesture.end()
        if isDictating { _ = await voice.dictation.stop() }
        await sending?.value
    }

    // MARK: Voice notes

    private func record() async {
        let isHeld = gesture.phase == .holding
        let isStarted = await attempt {
            do {
                try await voice.recorder.start(in: conversation, first: first(), incognito: isIncognito)
            } catch VoiceError.justAllowed where !isHeld {
                try await voice.recorder.start(in: conversation, first: first(), incognito: isIncognito)
            }
        }
        guard isStarted else { return gesture.end() }
        // A call, while the finger is still there: the user will choose.
        for await state in Observations({ [voice] in voice.recorder.state }) {
            if state == .paused { _ = gesture.lose() }
            if state == .idle || !gesture.isRecording { return }
        }
    }

    private func finish(_ field: Binding<String>) async {
        await attempt {
            guard var note = try await voice.recorder.finish() else { return notice = .holdToRecord }
            isWriting = true
            defer { isWriting = false }
            note.file.info.transcript = await text(of: note)
            guard isIncognito else {
                try await send(note)
                return note.discard()
            }
            defer { note.discard() }  // it has left, or it never will
            do {
                try await send(note)
            } catch let error where !(error is CancellationError) {
                guard let transcript = note.file.info.transcript else { return notice = .lost }
                field.wrappedValue = [field.wrappedValue, transcript].filter { !$0.isEmpty }.joined(separator: " ")
                notice = .leftAsWords
            }
        }
    }

    /// Null when this iPhone cannot, or not yet: the server then writes it down.
    private func text(of note: VoiceNote) async -> String? {
        guard let transcriber = try? await Transcriber(language: language, words: words) else { return nil }
        guard await Transcriber.readiness(language) == .ready else {
            Task { try? await transcriber.prepare() }  // for the next one
            return nil
        }
        let text = try? await transcriber.text(of: note.url)
        return text?.isEmpty == false ? text : nil
    }

    // MARK: Dictation

    private func dictate(in field: Binding<String>) async {
        isDictating = true
        defer { isDictating = false }
        guard await attempt({ try await voice.dictation.start(language: language, words: words) }) else { return }
        let before = field.wrappedValue
        var written = before
        for await (state, text) in Observations({ [voice] in (voice.dictation.state, voice.dictation.text) }) {
            guard field.wrappedValue == written else { return voice.dictation.cancel() }  // the user corrects it: it is over
            written = text.added(to: before)
            field.wrappedValue = written
            if state == .idle { break }
        }
        if voice.dictation.error != nil { notice = failure }
    }

    private var failure: Notice { isIncognito ? .failedIncognito : .failed }

    /// False when it did not work, and `notice` says why.
    @discardableResult private func attempt(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            return true
        } catch is CancellationError {
        } catch is Transcriber.Unavailable {
            notice = .dictationUnavailable
        } catch VoiceError.justAllowed {
            notice = .holdToRecord
        } catch VoiceError.notAllowed {
            notice = .microphoneRefused
        } catch VoiceError.busy {
            notice = .busy
        } catch {
            notice = failure
        }
        return false
    }
}
